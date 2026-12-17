"""
UrbanMove Taxi - automated test of the smart contract on Ganache.

Compiles contracts/UrbanMoveTaxi.sol, deploys it to a local Ganache node and runs
every scenario (successful flows + expected errors), printing the result of each.

Usage:
    1) ./scripts/start_ganache.sh            (in another terminal)
    2) pip install -r requirements.txt
    3) python scripts/interact.py
"""

from pathlib import Path

from solcx import compile_source, install_solc
from web3 import Web3
from web3.exceptions import ContractLogicError

GANACHE_URL = "http://127.0.0.1:8545"
SOLC_VERSION = "0.8.20"
CONTRACT_PATH = Path(__file__).resolve().parent.parent / "contracts" / "UrbanMoveTaxi.sol"
STATUS = ["Requested", "Accepted", "Started", "Completed", "Paid", "Cancelled"]

step_no = 0


def title(text):
    global step_no
    step_no += 1
    print(f"\n[{step_no:02d}] {text}")


def eth(w3, wei):
    return f"{w3.from_wei(wei, 'ether'):.4f} ETH"


def send(fn, tx):
    """Send a transaction and return the receipt."""
    tx_hash = fn.transact(tx)
    return w3.eth.wait_for_transaction_receipt(tx_hash)


def expect_revert(fn, tx):
    """Run a transaction that SHOULD fail and print the revert reason."""
    try:
        fn.transact(tx)
        print("   !! UNEXPECTED: transaction succeeded")
    except ContractLogicError as err:
        print(f"   OK - reverted as expected: {err}")
    except Exception as err:  # some Ganache versions raise ValueError instead
        print(f"   OK - reverted as expected: {err}")


def show_ride(contract, ride_id):
    r = contract.functions.getRide(ride_id).call()
    print(f"   Ride {ride_id}: passenger={r[0][:10]}... driver={r[1][:10]}... "
          f"fare={eth(w3, r[2])} status={STATUS[r[5]]}")


# ----------------------------------------------------------------------
# Connect + compile + deploy
# ----------------------------------------------------------------------
w3 = Web3(Web3.HTTPProvider(GANACHE_URL))
if not w3.is_connected():
    raise SystemExit("Cannot connect to Ganache. Run ./scripts/start_ganache.sh first.")

owner, driver, passenger = w3.eth.accounts[0], w3.eth.accounts[1], w3.eth.accounts[2]
print("Connected to Ganache, chain id", w3.eth.chain_id)
print(f"Owner (UrbanMove): {owner}\nDriver:            {driver}\nPassenger:         {passenger}")

install_solc(SOLC_VERSION)
compiled = compile_source(
    CONTRACT_PATH.read_text(),
    output_values=["abi", "bin"],
    solc_version=SOLC_VERSION,
    evm_version="paris",  # compatible with Ganache
)
_, interface = compiled.popitem()
abi, bytecode = interface["abi"], interface["bin"]

title("Deploy contract (Owner)")
factory = w3.eth.contract(abi=abi, bytecode=bytecode)
receipt = send(factory.constructor(), {"from": owner})
taxi = w3.eth.contract(address=receipt.contractAddress, abi=abi)
print("   Contract deployed at", receipt.contractAddress)

# ----------------------------------------------------------------------
# Driver verification
# ----------------------------------------------------------------------
licence_hash = Web3.keccak(text="SPSV-LICENCE-12345")

title("Register driver (Owner)")
receipt = send(taxi.functions.registerDriver(driver, licence_hash), {"from": owner})
ev = taxi.events.DriverRegistered().process_receipt(receipt)[0]["args"]
print(f"   Event DriverRegistered -> driver={ev['driver']}")

title("Register driver from non-owner (should fail)")
expect_revert(taxi.functions.registerDriver(passenger, licence_hash), {"from": passenger})

title("Register same driver twice (should fail)")
expect_revert(taxi.functions.registerDriver(driver, licence_hash), {"from": owner})

# ----------------------------------------------------------------------
# Happy path: request -> accept -> start -> complete -> confirm & pay
# ----------------------------------------------------------------------
pickup = taxi.functions.hashLocation("Dublin Airport", "s1").call()
dropoff = taxi.functions.hashLocation("Temple Bar", "s1").call()
title("Hash locations (privacy: only hashes go on-chain)")
print(f"   pickup  = {pickup.hex()}\n   dropoff = {dropoff.hex()}")

title("Request ride with 0 ETH (should fail)")
expect_revert(taxi.functions.requestRide(pickup, dropoff), {"from": passenger, "value": 0})

title("Passenger requests ride #1 with 1 ETH")
send(taxi.functions.requestRide(pickup, dropoff), {"from": passenger, "value": w3.to_wei(1, "ether")})
print("   Contract balance (escrow):", eth(w3, taxi.functions.contractBalance().call()))
show_ride(taxi, 1)

title("Unverified account tries to accept ride (should fail)")
expect_revert(taxi.functions.acceptRide(1), {"from": passenger})

title("Driver accepts ride #1")
send(taxi.functions.acceptRide(1), {"from": driver})
show_ride(taxi, 1)

title("Driver completes ride before starting (should fail)")
expect_revert(taxi.functions.completeRide(1), {"from": driver})

title("Driver starts and completes ride #1")
send(taxi.functions.startRide(1), {"from": driver})
send(taxi.functions.completeRide(1), {"from": driver})
show_ride(taxi, 1)

title("Driver claims payment immediately (should fail - window open)")
expect_revert(taxi.functions.claimPayment(1), {"from": driver})

title("Passenger confirms arrival -> payment released")
before = w3.eth.get_balance(driver)
receipt = send(taxi.functions.confirmAndPay(1), {"from": passenger})
ev = taxi.events.PaymentReleased().process_receipt(receipt)[0]["args"]
print(f"   Event PaymentReleased -> {eth(w3, ev['amount'])} to driver")
print("   Driver balance change:", eth(w3, w3.eth.get_balance(driver) - before))
show_ride(taxi, 1)

title("Passenger tries to pay twice (should fail)")
expect_revert(taxi.functions.confirmAndPay(1), {"from": passenger})

# ----------------------------------------------------------------------
# Cancellations
# ----------------------------------------------------------------------
title("Ride #2: cancel before acceptance -> full refund")
send(taxi.functions.requestRide(pickup, dropoff), {"from": passenger, "value": w3.to_wei(1, "ether")})
receipt = send(taxi.functions.cancelRide(2), {"from": passenger})
ev = taxi.events.RideCancelled().process_receipt(receipt)[0]["args"]
print(f"   Refund={eth(w3, ev['refund'])}  driverFee={eth(w3, ev['driverFee'])}")
show_ride(taxi, 2)

title("Ride #3: cancel after acceptance -> 90% refund, 10% fee to driver")
send(taxi.functions.requestRide(pickup, dropoff), {"from": passenger, "value": w3.to_wei(1, "ether")})
send(taxi.functions.acceptRide(3), {"from": driver})
receipt = send(taxi.functions.cancelRide(3), {"from": passenger})
ev = taxi.events.RideCancelled().process_receipt(receipt)[0]["args"]
print(f"   Refund={eth(w3, ev['refund'])}  driverFee={eth(w3, ev['driverFee'])}")

title("Ride #4: cancel after start (should fail)")
send(taxi.functions.requestRide(pickup, dropoff), {"from": passenger, "value": w3.to_wei(1, "ether")})
send(taxi.functions.acceptRide(4), {"from": driver})
send(taxi.functions.startRide(4), {"from": driver})
expect_revert(taxi.functions.cancelRide(4), {"from": passenger})

# ----------------------------------------------------------------------
# Driver claims payment after the confirmation window (time travel on Ganache)
# ----------------------------------------------------------------------
title("Ride #4: passenger never confirms -> driver claims after 1 hour")
send(taxi.functions.completeRide(4), {"from": driver})
w3.provider.make_request("evm_increaseTime", [3601])
w3.provider.make_request("evm_mine", [])
receipt = send(taxi.functions.claimPayment(4), {"from": driver})
ev = taxi.events.PaymentReleased().process_receipt(receipt)[0]["args"]
print(f"   Event PaymentReleased -> {eth(w3, ev['amount'])} to driver")
show_ride(taxi, 4)

title("Query a ride that does not exist (should fail)")
try:
    taxi.functions.getRide(99).call()
except Exception as err:
    print(f"   OK - reverted as expected: {err}")

title("Remove driver, then removed driver tries to accept (should fail)")
send(taxi.functions.removeDriver(driver), {"from": owner})
send(taxi.functions.requestRide(pickup, dropoff), {"from": passenger, "value": w3.to_wei(1, "ether")})
expect_revert(taxi.functions.acceptRide(5), {"from": driver})

print("\nFinal escrow balance:", eth(w3, taxi.functions.contractBalance().call()))
print("All scenarios executed.")
