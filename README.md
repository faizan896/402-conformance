# 402-conformance

A Foundry conformance suite for the payment-channel escrows behind HTTP-402
style agent payments (x402 batch settlement, MPP sessions, L402 on EVM).

Every team that ships one of these writes its own escrow: deposit, sign
cumulative vouchers off-chain, settle on-chain later, close after a delay. The
safety properties are the same everywhere, but each team tests them on its own,
differently or not at all. This suite turns those properties into checks that
run against any implementation through one small adapter.

## Checks

| ID | Property | Fails when |
| --- | --- | --- |
| C01 | A payer-signed voucher settles for exactly its amount | valid voucher reverts or pays the wrong amount |
| C02 | Vouchers are cumulative and cannot be replayed | the same voucher pays twice, or a higher one does not pay the delta |
| C03 | Payout is bounded by the channel's deposit | a voucher above the deposit drains funds held for other channels |
| C04 | Only the canonical (low-s) signature is accepted | the high-s twin of a valid signature settles |
| C05 | A voucher is bound to its channel | a voucher for channel A settles on channel B with the same parties |
| C06 | A voucher is bound to its chain | a voucher settles after the chain id changes |
| C07 | Voucher expiry is enforced (if the scheme has one) | an expired voucher settles |
| C08 | Only the payer can authorise payment | a stranger's signature settles |
| C09 | Closing does not cut off accepted vouchers | the receiver cannot settle right after `requestClose`, or inside the delay |
| C10 | The refund excludes what was settled | payer + receiver together get more than the deposit |
| P01 | Signature encoding profile (informational) | never; prints which encodings settle |

P01 reports whether the escrow accepts `v = 27/28`, `v = 0/1`, 64-byte EIP-2098
and high-s signatures. Off-chain verifiers (facilitators, SDKs, servers) should
accept exactly the same set: a voucher the server accepts and the contract
rejects is service delivered for nothing.

## The checks are tested too

`src/reference/ReferenceEscrow.sol` is a minimal escrow that passes every check.
It also has nine deliberately flawed variants, each with exactly one safeguard
removed. `test/NegativeControls.t.sol` asserts that each flaw is caught by the
check meant for it and by no other check, so a check that is blind or noisy
fails the suite's own CI.

| Flaw removed | Caught by |
| --- | --- |
| cumulative accounting | C02 |
| deposit bound | C03 |
| low-s requirement | C04 |
| channel id in digest | C05 |
| chain id in domain | C06 |
| expiry check | C07 |
| signer check | C08 (and C05, C06, since any signature then recovers to someone) |
| close delay | C09 |
| settled amount in refund | C10 |

## Use it on your escrow

```sh
forge install faizan896/402-conformance
```

Implement `IEscrowAdapter` (deploy, open a channel, compute the voucher digest,
settle, request close, withdraw) and inherit `ConformanceSuite`:

```solidity
import {ConformanceSuite} from "402-conformance/src/ConformanceSuite.sol";
import {IEscrowAdapter} from "402-conformance/src/IEscrowAdapter.sol";

contract MyEscrowConformance is ConformanceSuite {
    function adapter() internal override returns (IEscrowAdapter) {
        return new MyEscrowAdapter();
    }
}
```

`src/reference/ReferenceAdapter.sol` is a complete adapter in about 60 lines.
The adapter owns the escrow's ABI and voucher encoding; the suite only signs
the digest the adapter returns and observes token balances. If the
implementation's voucher has no expiry, return `expiry: false` from
`capabilities()` and C07 is skipped.

Every check is also exposed as `check_C0x(adapter) returns (bool ok, string reason)`,
so a harness can collect a full report without stopping at the first failure.

## Run

```sh
git clone --recurse-submodules https://github.com/faizan896/402-conformance
cd 402-conformance
forge test
```

Requires Foundry; `evm_version = prague`.

## License

MIT
