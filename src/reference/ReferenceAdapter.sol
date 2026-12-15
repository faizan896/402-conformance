// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Vm} from "forge-std/Vm.sol";
import {IEscrowAdapter} from "../IEscrowAdapter.sol";
import {ReferenceEscrow} from "./ReferenceEscrow.sol";
import {MockERC20} from "./MockERC20.sol";

contract ReferenceAdapter is IEscrowAdapter {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    ReferenceEscrow.Flaw public immutable flaw;
    ReferenceEscrow public escrow;
    MockERC20 public token;

    constructor(ReferenceEscrow.Flaw flaw_) {
        flaw = flaw_;
    }

    function name() external view returns (string memory) {
        return string.concat("ReferenceEscrow(flaw=", vm.toString(uint256(flaw)), ")");
    }

    function capabilities() external pure returns (Capabilities memory) {
        return Capabilities({expiry: true, closeDelay: 1 days});
    }

    function deploy() external {
        escrow = new ReferenceEscrow(flaw);
        token = new MockERC20();
    }

    function openChannel(address payer, address receiver, uint256 deposit, uint256 salt)
        external
        returns (Channel memory ch)
    {
        token.mint(payer, deposit);
        vm.startPrank(payer);
        token.approve(address(escrow), deposit);
        bytes32 id = escrow.open(receiver, token, deposit, salt);
        vm.stopPrank();
        ch = Channel({id: id, payer: payer, receiver: receiver, token: address(token), deposit: deposit});
    }

    function digest(Channel calldata ch, Voucher calldata v) external view returns (bytes32) {
        return escrow.voucherDigest(ch.id, v.cumulativeAmount, v.validUntil);
    }

    function settle(Channel calldata ch, Voucher calldata v, bytes calldata signature) external {
        vm.prank(ch.receiver);
        escrow.settle(ch.id, v.cumulativeAmount, v.validUntil, signature);
    }

    function requestClose(Channel calldata ch) external {
        vm.prank(ch.payer);
        escrow.requestClose(ch.id);
    }

    function withdraw(Channel calldata ch) external {
        vm.prank(ch.payer);
        escrow.withdraw(ch.id);
    }
}
