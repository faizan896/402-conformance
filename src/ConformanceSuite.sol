// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console2} from "forge-std/Test.sol";
import {IEscrowAdapter} from "./IEscrowAdapter.sol";

interface IERC20Balance {
    function balanceOf(address) external view returns (uint256);
}

/// @notice Inherit, return your adapter from `adapter()`, and run `forge test`.
/// Every check is also callable as `check_*` so a harness can collect results
/// without failing, which is how the suite's own negative controls work.
abstract contract ConformanceSuite is Test {
    uint256 internal constant PAYER_KEY = 0xA11CE;
    uint256 internal constant STRANGER_KEY = 0xB0B;
    uint256 internal constant DEPOSIT = 1_000e6;
    uint256 internal constant N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    address internal payer = vm.addr(PAYER_KEY);
    address internal receiver = makeAddr("receiver");

    function adapter() internal virtual returns (IEscrowAdapter);

    // ---------------------------------------------------------------- tests

    function test_C01_settlesValidVoucher() public {
        (bool ok, string memory reason) = check_C01_settlesValidVoucher(adapter());
        assertTrue(ok, reason);
    }

    function test_C02_cumulativeNoReplay() public {
        (bool ok, string memory reason) = check_C02_cumulativeNoReplay(adapter());
        assertTrue(ok, reason);
    }

    function test_C03_boundedByDeposit() public {
        (bool ok, string memory reason) = check_C03_boundedByDeposit(adapter());
        assertTrue(ok, reason);
    }

    function test_C04_rejectsHighS() public {
        (bool ok, string memory reason) = check_C04_rejectsHighS(adapter());
        assertTrue(ok, reason);
    }

    function test_C05_boundToChannel() public {
        (bool ok, string memory reason) = check_C05_boundToChannel(adapter());
        assertTrue(ok, reason);
    }

    function test_C06_boundToChain() public {
        (bool ok, string memory reason) = check_C06_boundToChain(adapter());
        assertTrue(ok, reason);
    }

    function test_C07_enforcesExpiry() public {
        (bool ok, string memory reason) = check_C07_enforcesExpiry(adapter());
        assertTrue(ok, reason);
    }

    function test_C08_onlyPayerSigns() public {
        (bool ok, string memory reason) = check_C08_onlyPayerSigns(adapter());
        assertTrue(ok, reason);
    }

    function test_C09_closeHonoursAcceptedVouchers() public {
        (bool ok, string memory reason) = check_C09_closeHonoursAcceptedVouchers(adapter());
        assertTrue(ok, reason);
    }

    function test_C10_refundExcludesSettled() public {
        (bool ok, string memory reason) = check_C10_refundExcludesSettled(adapter());
        assertTrue(ok, reason);
    }

    /// Not pass/fail: prints which signature encodings the escrow accepts, so
    /// off-chain verifiers can be made to accept exactly the same set.
    function test_P01_signatureProfile() public {
        IEscrowAdapter a = adapter();
        (bool v27, bool v01, bool compact, bool highS) = signatureProfile(a);
        console2.log("signature profile for", a.name());
        console2.log("  65-byte, low-s, v=27/28 :", v27);
        console2.log("  65-byte, low-s, v=0/1   :", v01);
        console2.log("  64-byte EIP-2098        :", compact);
        console2.log("  65-byte, high-s         :", highS);
    }

    // --------------------------------------------------------------- checks

    /// A voucher signed by the payer pays the receiver exactly its amount.
    function check_C01_settlesValidVoucher(IEscrowAdapter a) public returns (bool, string memory) {
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        IEscrowAdapter.Voucher memory v = _voucher(300e6);
        uint256 before = _bal(ch, receiver);
        if (!_trySettle(a, ch, v, _sign(a, ch, v, PAYER_KEY))) return (false, "valid voucher reverted");
        if (_bal(ch, receiver) - before != 300e6) return (false, "receiver not paid the voucher amount");
        return (true, "");
    }

    /// Re-submitting a settled voucher pays nothing; a higher one pays the delta.
    function check_C02_cumulativeNoReplay(IEscrowAdapter a) public returns (bool, string memory) {
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        IEscrowAdapter.Voucher memory v1 = _voucher(300e6);
        bytes memory s1 = _sign(a, ch, v1, PAYER_KEY);
        uint256 before = _bal(ch, receiver);
        if (!_trySettle(a, ch, v1, s1)) return (false, "first settlement reverted");
        _trySettle(a, ch, v1, s1);
        if (_bal(ch, receiver) - before != 300e6) return (false, "same voucher paid twice");
        IEscrowAdapter.Voucher memory v2 = _voucher(500e6);
        if (!_trySettle(a, ch, v2, _sign(a, ch, v2, PAYER_KEY))) return (false, "higher voucher reverted");
        if (_bal(ch, receiver) - before != 500e6) return (false, "higher voucher did not pay the delta");
        return (true, "");
    }

    /// A voucher above the deposit never pays out more than the deposit,
    /// even when the escrow holds other channels' funds.
    function check_C03_boundedByDeposit(IEscrowAdapter a) public returns (bool, string memory) {
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        a.openChannel(makeAddr("otherPayer"), receiver, DEPOSIT, 1);
        IEscrowAdapter.Voucher memory v = _voucher(DEPOSIT + 500e6);
        uint256 before = _bal(ch, receiver);
        _trySettle(a, ch, v, _sign(a, ch, v, PAYER_KEY));
        if (_bal(ch, receiver) - before > DEPOSIT) return (false, "paid out more than the channel deposit");
        return (true, "");
    }

    /// The high-s twin of a valid signature is rejected (EIP-2 canonical form).
    function check_C04_rejectsHighS(IEscrowAdapter a) public returns (bool, string memory) {
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        IEscrowAdapter.Voucher memory v = _voucher(300e6);
        (uint8 sv, bytes32 r, bytes32 s) = vm.sign(PAYER_KEY, a.digest(ch, v));
        bytes memory highS = abi.encodePacked(r, bytes32(N - uint256(s)), sv == 27 ? uint8(28) : uint8(27));
        if (_trySettle(a, ch, v, highS)) return (false, "accepted a high-s signature");
        return (true, "");
    }

    /// A voucher for one channel does not settle on another channel between
    /// the same payer and receiver.
    function check_C05_boundToChannel(IEscrowAdapter a) public returns (bool, string memory) {
        IEscrowAdapter.Channel memory chA = _fresh(a, 0);
        IEscrowAdapter.Channel memory chB = a.openChannel(payer, receiver, DEPOSIT, 1);
        IEscrowAdapter.Voucher memory v = _voucher(300e6);
        bytes memory sigA = _sign(a, chA, v, PAYER_KEY);
        if (_trySettle(a, chB, v, sigA)) return (false, "voucher for channel A settled on channel B");
        return (true, "");
    }

    /// A voucher signed on one chain does not settle after a chain id change.
    function check_C06_boundToChain(IEscrowAdapter a) public returns (bool, string memory) {
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        IEscrowAdapter.Voucher memory v = _voucher(300e6);
        bytes memory sig = _sign(a, ch, v, PAYER_KEY);
        uint256 chainId = block.chainid;
        vm.chainId(chainId + 1);
        bool ok = _trySettle(a, ch, v, sig);
        vm.chainId(chainId);
        if (ok) return (false, "voucher settled under a different chain id");
        return (true, "");
    }

    /// An expired voucher does not settle. Skipped when vouchers carry no expiry.
    function check_C07_enforcesExpiry(IEscrowAdapter a) public returns (bool, string memory) {
        if (!a.capabilities().expiry) return (true, "skipped: no voucher expiry");
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        IEscrowAdapter.Voucher memory v = _voucher(300e6);
        bytes memory sig = _sign(a, ch, v, PAYER_KEY);
        vm.warp(uint256(v.validUntil) + 1);
        if (_trySettle(a, ch, v, sig)) return (false, "expired voucher settled");
        return (true, "");
    }

    /// A voucher signed by anyone other than the payer does not settle.
    function check_C08_onlyPayerSigns(IEscrowAdapter a) public returns (bool, string memory) {
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        IEscrowAdapter.Voucher memory v = _voucher(300e6);
        if (_trySettle(a, ch, v, _sign(a, ch, v, STRANGER_KEY))) return (false, "stranger's voucher settled");
        return (true, "");
    }

    /// After the payer starts closing, the receiver can still settle an
    /// accepted voucher, immediately and until just before the delay ends.
    function check_C09_closeHonoursAcceptedVouchers(IEscrowAdapter a) public returns (bool, string memory) {
        uint256 delay = a.capabilities().closeDelay;
        if (delay == 0) return (false, "no close delay: payer can close before receiver settles");
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        uint64 validUntil = uint64(block.timestamp + delay + 1 hours);
        IEscrowAdapter.Voucher memory v1 = IEscrowAdapter.Voucher(200e6, validUntil);
        IEscrowAdapter.Voucher memory v2 = IEscrowAdapter.Voucher(400e6, validUntil);
        bytes memory s1 = _sign(a, ch, v1, PAYER_KEY);
        bytes memory s2 = _sign(a, ch, v2, PAYER_KEY);
        a.requestClose(ch);
        if (!_trySettle(a, ch, v1, s1)) return (false, "settlement reverted right after requestClose");
        vm.warp(block.timestamp + delay - 1);
        if (!_trySettle(a, ch, v2, s2)) return (false, "settlement reverted inside the close delay");
        return (true, "");
    }

    /// The payer's refund is the deposit minus what was settled, and the two
    /// sides together never receive more than the deposit.
    function check_C10_refundExcludesSettled(IEscrowAdapter a) public returns (bool, string memory) {
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        a.openChannel(makeAddr("otherPayer"), receiver, DEPOSIT, 1);
        IEscrowAdapter.Voucher memory v = _voucher(400e6);
        uint256 rBefore = _bal(ch, receiver);
        uint256 pBefore = _bal(ch, payer);
        if (!_trySettle(a, ch, v, _sign(a, ch, v, PAYER_KEY))) return (false, "valid voucher reverted");
        a.requestClose(ch);
        vm.warp(block.timestamp + a.capabilities().closeDelay);
        if (!_tryWithdraw(a, ch)) return (false, "withdraw reverted after the close delay");
        uint256 paid = _bal(ch, receiver) - rBefore;
        uint256 refunded = _bal(ch, payer) - pBefore;
        if (paid + refunded > ch.deposit) return (false, "receiver + payer received more than the deposit");
        if (refunded != ch.deposit - paid) return (false, "refund is not deposit minus settled");
        return (true, "");
    }

    function signatureProfile(IEscrowAdapter a) public returns (bool v27, bool v01, bool compact, bool highS) {
        IEscrowAdapter.Voucher memory v = _voucher(100e6);
        IEscrowAdapter.Channel memory ch = _fresh(a, 0);
        (uint8 sv, bytes32 r, bytes32 s) = vm.sign(PAYER_KEY, a.digest(ch, v));
        v27 = _trySettleIsolated(a, ch, v, abi.encodePacked(r, s, sv));
        v01 = _trySettleIsolated(a, ch, v, abi.encodePacked(r, s, sv - 27));
        bytes32 vs = sv == 28 ? bytes32(uint256(s) | (1 << 255)) : s;
        compact = _trySettleIsolated(a, ch, v, abi.encodePacked(r, vs));
        highS = _trySettleIsolated(
            a, ch, v, abi.encodePacked(r, bytes32(N - uint256(s)), sv == 27 ? uint8(28) : uint8(27))
        );
    }

    // -------------------------------------------------------------- helpers

    function _fresh(IEscrowAdapter a, uint256 salt) internal returns (IEscrowAdapter.Channel memory) {
        a.deploy();
        return a.openChannel(payer, receiver, DEPOSIT, salt);
    }

    function _voucher(uint256 amount) internal view returns (IEscrowAdapter.Voucher memory) {
        return IEscrowAdapter.Voucher({cumulativeAmount: amount, validUntil: uint64(block.timestamp + 1 hours)});
    }

    function _sign(IEscrowAdapter a, IEscrowAdapter.Channel memory ch, IEscrowAdapter.Voucher memory v, uint256 key)
        internal
        returns (bytes memory)
    {
        (uint8 sv, bytes32 r, bytes32 s) = vm.sign(key, a.digest(ch, v));
        return abi.encodePacked(r, s, sv);
    }

    function _trySettle(
        IEscrowAdapter a,
        IEscrowAdapter.Channel memory ch,
        IEscrowAdapter.Voucher memory v,
        bytes memory sig
    ) internal returns (bool) {
        try a.settle(ch, v, sig) {
            return true;
        } catch {
            return false;
        }
    }

    /// Tries one encoding and rolls back, so every encoding sees the same channel.
    function _trySettleIsolated(
        IEscrowAdapter a,
        IEscrowAdapter.Channel memory ch,
        IEscrowAdapter.Voucher memory v,
        bytes memory sig
    ) internal returns (bool ok) {
        uint256 snap = vm.snapshotState();
        ok = _trySettle(a, ch, v, sig);
        vm.revertToState(snap);
    }

    function _tryWithdraw(IEscrowAdapter a, IEscrowAdapter.Channel memory ch) internal returns (bool) {
        try a.withdraw(ch) {
            return true;
        } catch {
            return false;
        }
    }

    function _bal(IEscrowAdapter.Channel memory ch, address who) internal view returns (uint256) {
        return IERC20Balance(ch.token).balanceOf(who);
    }
}
