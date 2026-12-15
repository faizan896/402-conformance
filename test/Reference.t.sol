// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ConformanceSuite} from "../src/ConformanceSuite.sol";
import {LifecycleSuite} from "../src/LifecycleSuite.sol";
import {IEscrowAdapter} from "../src/IEscrowAdapter.sol";
import {ReferenceAdapter} from "../src/reference/ReferenceAdapter.sol";
import {ReferenceEscrow} from "../src/reference/ReferenceEscrow.sol";

/// The reference escrow passes every check.
contract ReferenceConformance is ConformanceSuite {
    function adapter() internal override returns (IEscrowAdapter) {
        return new ReferenceAdapter(ReferenceEscrow.Flaw.None);
    }
}

contract ReferenceLifecycle is LifecycleSuite {
    function adapter() internal override returns (IEscrowAdapter) {
        return new ReferenceAdapter(ReferenceEscrow.Flaw.None);
    }
}
