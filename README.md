# UrbanMove Taxi Services – Blockchain Booking & Payment Prototype

CA2 – Blockchain | CCT College Dublin

|                    |                                                             |
| ------------------ | ----------------------------------------------------------- |
| **Student name**   | Willian Cesar Lino Bittencourt                              |
| **Student number** | 2024419                                                     |
| **Assignment**     | CA2 – Robust Blockchain Solutions / UrbanMove Taxi Services |

## Overview

Prototype smart contract that automates a taxi booking and fare payment between a
passenger and a verified taxi driver. The passenger's fare is held in escrow by the
contract and released to the driver only when the journey is completed.

**Stack:** Solidity · Remix IDE · Ganache · MetaMask · Python · Shell script

## Repository structure

```
contracts/     UrbanMoveTaxi.sol      – smart contract (Question 2)
scripts/       start_ganache.sh       – starts the local blockchain
               interact.py            – Python (web3.py) script: deploy + all scenarios
screenshots/   execution evidence for every output (success + error cases)
docs/          poster, diagram (Question 3), references
```

## Ride lifecycle

```
Requested ──► Accepted ──► Started ──► Completed ──► Paid
    │             │
    └──────┬──────┘
           ▼
       Cancelled
```

## How to run (Remix + Ganache + MetaMask)

1. Start Ganache: `./scripts/start_ganache.sh` (or the Ganache desktop app).
2. In MetaMask, add the network `http://127.0.0.1:8545` (Chain ID 1337) and import
   3 Ganache accounts: **Owner (UrbanMove)**, **Driver**, **Passenger**.
3. Open `contracts/UrbanMoveTaxi.sol` in Remix, compile with **0.8.20** and, under
   _Advanced Configurations_, set **EVM version = paris** (Ganache does not support newer opcodes).
4. Deploy tab → Environment: _Injected Provider – MetaMask_ → deploy from the Owner account.

## How to run (Python + Ganache, automated)

```bash
./scripts/start_ganache.sh          # terminal 1
pip install -r requirements.txt     # terminal 2
python scripts/interact.py          # compiles, deploys and runs every scenario
```

## Test scenarios (one screenshot each)

| #   | Scenario                                        | Account   | Expected                            |
| --- | ----------------------------------------------- | --------- | ----------------------------------- |
| 1   | Deploy contract                                 | Owner     | Contract address shown              |
| 2   | `registerDriver(driver, hash)`                  | Owner     | `DriverRegistered` event            |
| 3   | `registerDriver` from non-owner                 | Passenger | ❌ "Only UrbanMove can do this"     |
| 4   | `hashLocation("Dublin Airport","s1")`           | any       | bytes32 hash                        |
| 5   | `requestRide(pickup, dropoff)` with value 1 ETH | Passenger | `RideRequested`, balance 1 ETH      |
| 6   | `requestRide` with value 0                      | Passenger | ❌ "Fare must be greater than zero" |
| 7   | `acceptRide(1)` by unverified account           | Passenger | ❌ "Driver is not verified"         |
| 8   | `acceptRide(1)`                                 | Driver    | `RideAccepted`                      |
| 9   | `completeRide(1)` before start                  | Driver    | ❌ "Ride must be started first"     |
| 10  | `startRide(1)` → `completeRide(1)`              | Driver    | `RideStarted`, `RideCompleted`      |
| 11  | `claimPayment(1)` immediately                   | Driver    | ❌ "Confirmation window still open" |
| 12  | `confirmAndPay(1)`                              | Passenger | `PaymentReleased`, driver +1 ETH    |
| 13  | `getRide(1)`                                    | any       | status = 4 (Paid)                   |
| 14  | New ride → `cancelRide` before acceptance       | Passenger | full refund                         |
| 15  | New ride → accept → `cancelRide`                | Passenger | 90% refund, 10% fee to driver       |
| 16  | `cancelRide` on a started ride                  | Passenger | ❌ "Ride cannot be cancelled now"   |
| 17  | `getRide(99)`                                   | any       | ❌ "Ride does not exist"            |

## References

Finck, M. (2019) _Blockchain and the General Data Protection Regulation: Can distributed ledgers be squared with European data protection law?_ Brussels: European Parliamentary Research Service (EPRS), PE 634.445.

Szabo, N. (1997) 'Formalizing and Securing Relationships on Public Networks', _First Monday_, 2(9). doi:10.5210/fm.v2i9.548.

Zheng, Z., Xie, S., Dai, H., Chen, X. and Wang, H. (2017) 'An Overview of Blockchain Technology: Architecture, Consensus, and Future Trends', _2017 IEEE International Congress on Big Data_. Honolulu, 25–30 June. IEEE, pp. 557–564. doi:10.1109/BigDataCongress.2017.85.
