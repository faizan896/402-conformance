// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {x402BatchSettlement} from "x402/x402BatchSettlement.sol";
import {LifecycleSuite} from "../src/LifecycleSuite.sol";
import {IEscrowAdapter} from "../src/IEscrowAdapter.sol";
import {X402Adapter} from "./adapters/X402Adapter.sol";

contract X402Conformance is LifecycleSuite {
    function adapter() internal override returns (IEscrowAdapter) {
        return new X402Adapter();
    }

    function test_X01_batchClaimSharesOneSettlementWithoutMixingChannels() public {
        x402BatchSettlement settlement = X402Adapter(address(escrow)).settlement();
        uint256 key = 0xB471;
        address signer = vm.addr(key);
        IEscrowAdapter.Channel memory first = escrow.openChannel(signer, receiver, 1_000e6, 0);
        IEscrowAdapter.Channel memory second = escrow.openChannel(signer, receiver, 1_000e6, 1);

        x402BatchSettlement.VoucherClaim[] memory claims = new x402BatchSettlement.VoucherClaim[](2);
        claims[0] = _partialClaim(first, 500e6, 200e6, key);
        claims[1] = _partialClaim(second, 600e6, 300e6, key);
        vm.prank(receiver);
        settlement.claim(claims);

        (, uint128 firstClaimed) = settlement.channels(first.id);
        (, uint128 secondClaimed) = settlement.channels(second.id);
        assertEq(firstClaimed, 200e6, "first channel");
        assertEq(secondClaimed, 300e6, "second channel");

        X402Adapter fixture = X402Adapter(address(escrow));
        assertEq(fixture.token().balanceOf(receiver), 0, "claim must not transfer tokens");
        settlement.settle(receiver, first.token);
        assertEq(fixture.token().balanceOf(receiver), 500e6);
        assertEq(fixture.token().balanceOf(address(settlement)), 1_500e6);
    }

    function _partialClaim(IEscrowAdapter.Channel memory ch, uint128 ceiling, uint128 cumulative, uint256 key)
        private
        view
        returns (x402BatchSettlement.VoucherClaim memory)
    {
        bytes32 digest = escrow.digest(ch, IEscrowAdapter.Voucher(ceiling, 0));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        x402BatchSettlement.ChannelConfig memory config = X402Adapter(address(escrow)).configFor(ch.id);
        return x402BatchSettlement.VoucherClaim({
            voucher: x402BatchSettlement.Voucher({channel: config, maxClaimableAmount: ceiling}),
            signature: abi.encodePacked(r, s, v),
            totalClaimed: cumulative
        });
    }
}
