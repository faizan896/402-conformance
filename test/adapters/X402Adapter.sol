// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Vm} from "forge-std/Vm.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {x402BatchSettlement} from "x402/x402BatchSettlement.sol";
import {IDepositCollector} from "x402/interfaces/IDepositCollector.sol";
import {IEscrowAdapter} from "../../src/IEscrowAdapter.sol";
import {MockERC20} from "../../src/reference/MockERC20.sol";

contract TestDepositCollector is IDepositCollector {
    address private immutable settlement;

    constructor(address settlement_) {
        settlement = settlement_;
    }

    function collect(address payer, address token, uint256 amount, bytes32, bytes calldata) external {
        require(msg.sender == settlement, "not settlement");
        require(MockERC20(token).transferFrom(payer, settlement, amount), "transfer failed");
    }
}

contract X402Adapter is IEscrowAdapter {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint40 private constant WITHDRAW_DELAY = 1 days;

    x402BatchSettlement public settlement;
    MockERC20 public token;
    TestDepositCollector private collector;
    mapping(bytes32 => x402BatchSettlement.ChannelConfig) private configs;

    function name() external pure returns (string memory) {
        return "x402BatchSettlement";
    }

    function capabilities() external pure returns (Capabilities memory) {
        return Capabilities({expiry: false, closeDelay: WITHDRAW_DELAY});
    }

    function deploy() external {
        settlement = x402BatchSettlement(vm.deployCode("x402BatchSettlement.sol:x402BatchSettlement"));
        token = new MockERC20();
        collector = new TestDepositCollector(address(settlement));
    }

    function openChannel(address payer, address receiver, uint256 deposit, uint256 salt)
        external
        returns (Channel memory)
    {
        uint128 amount = SafeCast.toUint128(deposit);
        x402BatchSettlement.ChannelConfig memory config = x402BatchSettlement.ChannelConfig({
            payer: payer,
            payerAuthorizer: payer,
            receiver: receiver,
            receiverAuthorizer: receiver,
            token: address(token),
            withdrawDelay: WITHDRAW_DELAY,
            salt: bytes32(salt)
        });
        bytes32 id = settlement.getChannelId(config);
        configs[id] = config;

        token.mint(payer, amount);
        vm.startPrank(payer);
        token.approve(address(collector), amount);
        settlement.deposit(config, amount, address(collector), "");
        vm.stopPrank();

        return Channel({id: id, payer: payer, receiver: receiver, token: address(token), deposit: amount});
    }

    function digest(Channel calldata ch, Voucher calldata v) external view returns (bytes32) {
        return
            settlement.getVoucherDigest(settlement.getChannelId(configs[ch.id]), SafeCast.toUint128(v.cumulativeAmount));
    }

    function configFor(bytes32 id) external view returns (x402BatchSettlement.ChannelConfig memory) {
        return configs[id];
    }

    function settle(Channel calldata ch, Voucher calldata v, bytes calldata signature) external {
        uint128 amount = SafeCast.toUint128(v.cumulativeAmount);
        x402BatchSettlement.VoucherClaim[] memory claims = new x402BatchSettlement.VoucherClaim[](1);
        claims[0] = x402BatchSettlement.VoucherClaim({
            voucher: x402BatchSettlement.Voucher({channel: configs[ch.id], maxClaimableAmount: amount}),
            signature: signature,
            totalClaimed: amount
        });
        vm.prank(ch.receiver);
        settlement.claim(claims);
        settlement.settle(ch.receiver, ch.token);
    }

    function requestClose(Channel calldata ch) external {
        x402BatchSettlement.ChannelConfig memory config = configs[ch.id];
        (uint128 balance, uint128 claimed) = settlement.channels(ch.id);
        vm.prank(ch.payer);
        settlement.initiateWithdraw(config, balance - claimed);
    }

    function withdraw(Channel calldata ch) external {
        x402BatchSettlement.ChannelConfig memory config = configs[ch.id];
        vm.prank(ch.payer);
        settlement.finalizeWithdraw(config);
    }
}
