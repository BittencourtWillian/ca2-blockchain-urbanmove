// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title  UrbanMove Taxi - Booking & Payment Escrow (prototype)
 * @notice Automates a taxi booking between a passenger and a verified driver.
 *         The passenger locks the fare in the contract when booking; the fare is
 *         released to the driver only after the journey is completed.
 *
 * Ride lifecycle:
 *   Requested -> Accepted -> Started -> Completed -> Paid
 *   Requested / Accepted -> Cancelled
 *
 * Privacy note: pickup and drop-off locations are NEVER stored in plain text.
 * Only salted hashes are stored on-chain; the real addresses stay off-chain
 * (UrbanMove database), which supports GDPR data minimisation.
 */
contract UrbanMoveTaxi {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------
    enum RideStatus { Requested, Accepted, Started, Completed, Paid, Cancelled }

    struct Ride {
        address passenger;
        address driver;
        uint256 fare;          // in wei, locked in escrow
        bytes32 pickupHash;    // keccak256(location + salt)
        bytes32 dropoffHash;   // keccak256(location + salt)
        RideStatus status;
        uint256 completedAt;   // timestamp when driver marked it completed
    }

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------
    address public immutable owner;                       // UrbanMove operator
    uint256 public constant CANCELLATION_FEE_PERCENT = 10; // paid to driver if passenger cancels after acceptance
    uint256 public constant CONFIRMATION_WINDOW = 1 hours; // driver can claim payment if passenger does not confirm

    uint256 public rideCount;
    mapping(uint256 => Ride) public rides;
    mapping(address => bool) public verifiedDrivers;
    mapping(address => bytes32) public driverLicenceHash; // hash of SPSV licence, not the licence itself

    // ------------------------------------------------------------------
    // Events (public, auditable journey record)
    // ------------------------------------------------------------------
    event DriverRegistered(address indexed driver, bytes32 licenceHash);
    event DriverRemoved(address indexed driver);
    event RideRequested(uint256 indexed rideId, address indexed passenger, uint256 fare);
    event RideAccepted(uint256 indexed rideId, address indexed driver);
    event RideStarted(uint256 indexed rideId);
    event RideCompleted(uint256 indexed rideId, uint256 completedAt);
    event PaymentReleased(uint256 indexed rideId, address indexed driver, uint256 amount);
    event RideCancelled(uint256 indexed rideId, uint256 refund, uint256 driverFee);

    // ------------------------------------------------------------------
    // Modifiers
    // ------------------------------------------------------------------
    modifier onlyOwner() {
        require(msg.sender == owner, "Only UrbanMove can do this");
        _;
    }

    modifier rideExists(uint256 rideId) {
        require(rideId > 0 && rideId <= rideCount, "Ride does not exist");
        _;
    }

    modifier onlyPassenger(uint256 rideId) {
        require(msg.sender == rides[rideId].passenger, "Only the passenger can do this");
        _;
    }

    modifier onlyAssignedDriver(uint256 rideId) {
        require(msg.sender == rides[rideId].driver, "Only the assigned driver can do this");
        _;
    }

    constructor() {
        owner = msg.sender;
    }

    // ------------------------------------------------------------------
    // Driver management (driver verification)
    // ------------------------------------------------------------------
    function registerDriver(address driver, bytes32 licenceHash) external onlyOwner {
        require(driver != address(0), "Invalid driver address");
        require(!verifiedDrivers[driver], "Driver already registered");
        verifiedDrivers[driver] = true;
        driverLicenceHash[driver] = licenceHash;
        emit DriverRegistered(driver, licenceHash);
    }

    function removeDriver(address driver) external onlyOwner {
        require(verifiedDrivers[driver], "Driver not registered");
        verifiedDrivers[driver] = false;
        emit DriverRemoved(driver);
    }

    // ------------------------------------------------------------------
    // Booking flow
    // ------------------------------------------------------------------

    /// @notice Passenger books a ride and locks the fare (send ETH as msg.value).
    function requestRide(bytes32 pickupHash, bytes32 dropoffHash) external payable returns (uint256) {
        require(msg.value > 0, "Fare must be greater than zero");

        rideCount++;
        rides[rideCount] = Ride({
            passenger: msg.sender,
            driver: address(0),
            fare: msg.value,
            pickupHash: pickupHash,
            dropoffHash: dropoffHash,
            status: RideStatus.Requested,
            completedAt: 0
        });

        emit RideRequested(rideCount, msg.sender, msg.value);
        return rideCount;
    }

    /// @notice A verified driver accepts an open ride.
    function acceptRide(uint256 rideId) external rideExists(rideId) {
        require(verifiedDrivers[msg.sender], "Driver is not verified");
        Ride storage r = rides[rideId];
        require(r.status == RideStatus.Requested, "Ride is not available");
        require(r.passenger != msg.sender, "Driver cannot accept own booking");

        r.driver = msg.sender;
        r.status = RideStatus.Accepted;
        emit RideAccepted(rideId, msg.sender);
    }

    function startRide(uint256 rideId) external rideExists(rideId) onlyAssignedDriver(rideId) {
        Ride storage r = rides[rideId];
        require(r.status == RideStatus.Accepted, "Ride must be accepted first");
        r.status = RideStatus.Started;
        emit RideStarted(rideId);
    }

    function completeRide(uint256 rideId) external rideExists(rideId) onlyAssignedDriver(rideId) {
        Ride storage r = rides[rideId];
        require(r.status == RideStatus.Started, "Ride must be started first");
        r.status = RideStatus.Completed;
        r.completedAt = block.timestamp;
        emit RideCompleted(rideId, block.timestamp);
    }

    // ------------------------------------------------------------------
    // Payment release
    // ------------------------------------------------------------------

    /// @notice Passenger confirms arrival -> fare is released to the driver.
    function confirmAndPay(uint256 rideId) external rideExists(rideId) onlyPassenger(rideId) {
        Ride storage r = rides[rideId];
        require(r.status == RideStatus.Completed, "Ride is not completed");
        _releasePayment(rideId, r);
    }

    /// @notice If the passenger never confirms, the driver can claim after the window.
    function claimPayment(uint256 rideId) external rideExists(rideId) onlyAssignedDriver(rideId) {
        Ride storage r = rides[rideId];
        require(r.status == RideStatus.Completed, "Ride is not completed");
        require(block.timestamp >= r.completedAt + CONFIRMATION_WINDOW, "Confirmation window still open");
        _releasePayment(rideId, r);
    }

    /// @notice Passenger cancels. Full refund before acceptance, 10% fee to driver after.
    function cancelRide(uint256 rideId) external rideExists(rideId) onlyPassenger(rideId) {
        Ride storage r = rides[rideId];
        require(
            r.status == RideStatus.Requested || r.status == RideStatus.Accepted,
            "Ride cannot be cancelled now"
        );

        uint256 driverFee = 0;
        if (r.status == RideStatus.Accepted) {
            driverFee = (r.fare * CANCELLATION_FEE_PERCENT) / 100;
        }
        uint256 refund = r.fare - driverFee;

        // Effects before interactions (protects against re-entrancy)
        r.status = RideStatus.Cancelled;
        r.fare = 0;

        if (driverFee > 0) _send(r.driver, driverFee);
        _send(r.passenger, refund);

        emit RideCancelled(rideId, refund, driverFee);
    }

    // ------------------------------------------------------------------
    // Views / helpers
    // ------------------------------------------------------------------
    function getRide(uint256 rideId) external view rideExists(rideId) returns (Ride memory) {
        return rides[rideId];
    }

    function contractBalance() external view returns (uint256) {
        return address(this).balance;
    }

    /// @notice Helper for testing in Remix: produce the hash to pass to requestRide.
    function hashLocation(string calldata location, string calldata salt) external pure returns (bytes32) {
        return keccak256(abi.encodePacked(location, salt));
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------
    function _releasePayment(uint256 rideId, Ride storage r) private {
        uint256 amount = r.fare;
        r.status = RideStatus.Paid;
        r.fare = 0;
        _send(r.driver, amount);
        emit PaymentReleased(rideId, r.driver, amount);
    }

    function _send(address to, uint256 amount) private {
        (bool ok, ) = payable(to).call{value: amount}("");
        require(ok, "Transfer failed");
    }
}
