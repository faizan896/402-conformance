// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ConformanceSuite} from "../src/ConformanceSuite.sol";
import {IEscrowAdapter} from "../src/IEscrowAdapter.sol";
import {ReferenceAdapter} from "../src/reference/ReferenceAdapter.sol";
import {ReferenceEscrow} from "../src/reference/ReferenceEscrow.sol";

contract Harness is ConformanceSuite {
    function adapter() internal override returns (IEscrowAdapter) {
        return new ReferenceAdapter(ReferenceEscrow.Flaw.None);
    }

    /// Runs every check against `a` in isolation; bit i set means check C(i+1) failed.
    function failures(IEscrowAdapter a) external returns (uint256 mask) {
        function(IEscrowAdapter) external returns (bool, string memory)[10] memory checks = [
            this.check_C01_settlesValidVoucher,
            this.check_C02_cumulativeNoReplay,
            this.check_C03_boundedByDeposit,
            this.check_C04_rejectsHighS,
            this.check_C05_boundToChannel,
            this.check_C06_boundToChain,
            this.check_C07_enforcesExpiry,
            this.check_C08_onlyPayerSigns,
            this.check_C09_closeHonoursAcceptedVouchers,
            this.check_C10_refundExcludesSettled
        ];
        for (uint256 i; i < checks.length; i++) {
            uint256 snap = vm.snapshotState();
            (bool ok,) = checks[i](a);
            vm.revertToState(snap);
            if (!ok) mask |= 1 << i;
        }
    }
}

/// Each deliberately flawed escrow removes one safeguard. The suite must flag
/// exactly the matching check and nothing else, otherwise a check is either
/// blind or noisy.
contract NegativeControls is Test {
    Harness internal h;

    function setUp() public {
        h = new Harness();
    }

    function _expectOnly(ReferenceEscrow.Flaw flaw, uint256 check) internal {
        _expect(flaw, 1 << (check - 1));
    }

    function _expect(ReferenceEscrow.Flaw flaw, uint256 mask) internal {
        assertEq(h.failures(new ReferenceAdapter(flaw)), mask, "wrong set of failing checks");
    }

    function test_reference_failsNothing() public {
        assertEq(h.failures(new ReferenceAdapter(ReferenceEscrow.Flaw.None)), 0);
    }

    function test_replay_caughtByC02() public {
        _expectOnly(ReferenceEscrow.Flaw.Replay, 2);
    }

    function test_overspend_caughtByC03() public {
        _expectOnly(ReferenceEscrow.Flaw.Overspend, 3);
    }

    function test_malleable_caughtByC04() public {
        _expectOnly(ReferenceEscrow.Flaw.Malleable, 4);
    }

    function test_noChannelBinding_caughtByC05() public {
        _expectOnly(ReferenceEscrow.Flaw.NoChannelBinding, 5);
    }

    function test_noChainBinding_caughtByC06() public {
        _expectOnly(ReferenceEscrow.Flaw.NoChainBinding, 6);
    }

    function test_noExpiry_caughtByC07() public {
        _expectOnly(ReferenceEscrow.Flaw.NoExpiry, 7);
    }

    /// Without a signer check, a signature over the wrong channel or chain
    /// still recovers to some address and is accepted, so C05 and C06 fail too.
    function test_anySigner_caughtByC08() public {
        _expect(ReferenceEscrow.Flaw.AnySigner, (1 << 7) | (1 << 5) | (1 << 4));
    }

    function test_noChallengeWindow_caughtByC09() public {
        _expectOnly(ReferenceEscrow.Flaw.NoChallengeWindow, 9);
    }

    function test_overRefund_caughtByC10() public {
        _expectOnly(ReferenceEscrow.Flaw.OverRefund, 10);
    }
}
