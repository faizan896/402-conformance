// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IEscrowAdapter} from "./IEscrowAdapter.sol";

interface IERC20Balance {
    function balanceOf(address) external view returns (uint256);
}

abstract contract LifecycleSuite is Test {
    uint256 private constant PAYER_KEY = 0xA11CE;
    uint256 private constant DEPOSIT = 1_000e6;

    address internal payer;
    address internal receiver;
    IEscrowAdapter internal escrow;

    function adapter() internal virtual returns (IEscrowAdapter);

    function setUp() public virtual {
        payer = vm.addr(PAYER_KEY);
        receiver = makeAddr("receiver");
        escrow = adapter();
        escrow.deploy();
    }

    function test_L01_validVoucherPaysExactly() public {
        IEscrowAdapter.Channel memory ch = _open(0);
        _settleAndAssert(ch, _voucher(300e6), 300e6);
    }

    function test_L02_retryDoesNotPayTwice() public {
        IEscrowAdapter.Channel memory ch = _open(0);
        IEscrowAdapter.Voucher memory voucher = _voucher(300e6);
        bytes memory signature = _sign(ch, voucher);
        uint256 before = _balance(ch.token, receiver);
        escrow.settle(ch, voucher, signature);
        uint256 paid = _balance(ch.token, receiver);
        assertEq(paid - before, voucher.cumulativeAmount, "initial credit");
        try escrow.settle(ch, voucher, signature) {} catch {}
        assertEq(_balance(ch.token, receiver), paid, "retry changed receiver balance");
        _settleAndAssert(ch, _voucher(400e6), 100e6);
    }

    function testFuzz_L03_cumulativePaymentsConserveDeposit(uint256 firstAmount, uint256 secondAmount) public {
        uint256 first = _bound(firstAmount, 1, DEPOSIT - 2);
        uint256 second = _bound(secondAmount, first + 1, DEPOSIT - 1);
        IEscrowAdapter.Channel memory ch = _open(0);
        uint256 payerBefore = _balance(ch.token, payer);
        _settleAndAssert(ch, _voucher(first), first);
        _settleAndAssert(ch, _voucher(second), second - first);
        escrow.requestClose(ch);
        vm.warp(block.timestamp + escrow.capabilities().closeDelay);
        escrow.withdraw(ch);
        assertEq(_balance(ch.token, payer), payerBefore + DEPOSIT - second);
    }

    function test_L04_digestBindsVoucherAmount() public {
        IEscrowAdapter.Channel memory ch = _open(0);
        assertNotEq(escrow.digest(ch, _voucher(300e6)), escrow.digest(ch, _voucher(301e6)), "amount is not bound");
    }

    function test_L05_digestBindsChannel() public {
        IEscrowAdapter.Channel memory first = _open(0);
        IEscrowAdapter.Channel memory second = _open(1);
        assertNotEq(first.id, second.id, "distinct salts gave the same channel");
        IEscrowAdapter.Voucher memory voucher = _voucher(300e6);
        assertNotEq(escrow.digest(first, voucher), escrow.digest(second, voucher), "channel is not bound");
    }

    function test_L06_digestBindsChain() public {
        IEscrowAdapter.Channel memory ch = _open(0);
        IEscrowAdapter.Voucher memory voucher = _voucher(300e6);
        bytes32 original = escrow.digest(ch, voucher);
        uint256 originalChain = block.chainid;
        vm.chainId(originalChain ^ 1);
        bytes32 otherChain = escrow.digest(ch, voucher);
        vm.chainId(originalChain);
        assertNotEq(original, otherChain, "chain is not bound");
    }

    function test_L07_expiryIsEnforcedWhenSupported() public {
        vm.skip(!escrow.capabilities().expiry);
        IEscrowAdapter.Channel memory ch = _open(0);
        IEscrowAdapter.Voucher memory voucher = _voucher(300e6);
        bytes memory signature = _sign(ch, voucher);
        uint256 before = _balance(ch.token, receiver);
        vm.warp(uint256(voucher.validUntil) + 1);
        try escrow.settle(ch, voucher, signature) {} catch {}
        assertEq(_balance(ch.token, receiver), before, "expired voucher changed receiver balance");
    }

    function test_L08_validVoucherSettlesDuringCloseWindow() public {
        uint256 delay = escrow.capabilities().closeDelay;
        assertGt(delay, 0, "expected a close window");
        uint256 closeAt = block.timestamp + delay;
        IEscrowAdapter.Channel memory ch = _open(0);
        IEscrowAdapter.Voucher memory voucher = _voucher(300e6, delay + 1 hours);
        bytes memory signature = _sign(ch, voucher);
        uint256 before = _balance(ch.token, receiver);
        uint256 payerBefore = _balance(ch.token, payer);
        escrow.requestClose(ch);
        vm.warp(closeAt - 1);
        escrow.settle(ch, voucher, signature);
        assertEq(_balance(ch.token, receiver), before + voucher.cumulativeAmount);
        vm.warp(closeAt);
        escrow.withdraw(ch);
        assertEq(_balance(ch.token, payer), payerBefore + DEPOSIT - voucher.cumulativeAmount);
    }

    function test_L09_refundPreservesClaimsAndOtherChannels() public {
        IEscrowAdapter.Channel memory first = _open(0);
        IEscrowAdapter.Channel memory second = _open(1);
        assertEq(first.token, second.token, "adapter must use one token per deployment");
        _settleAndAssert(first, _voucher(400e6), 400e6);
        uint256 before = _balance(first.token, payer);
        escrow.requestClose(first);
        vm.warp(block.timestamp + escrow.capabilities().closeDelay);
        escrow.withdraw(first);
        assertEq(_balance(first.token, payer), before + DEPOSIT - 400e6, "incorrect payer refund");
        _settleAndAssert(second, _voucher(DEPOSIT), DEPOSIT);
    }

    function _open(uint256 salt) private returns (IEscrowAdapter.Channel memory ch) {
        ch = escrow.openChannel(payer, receiver, DEPOSIT, salt);
        assertEq(ch.payer, payer, "adapter returned the wrong payer");
        assertEq(ch.receiver, receiver, "adapter returned the wrong receiver");
        assertEq(ch.deposit, DEPOSIT, "adapter returned the wrong deposit");
    }

    function _voucher(uint256 amount) private view returns (IEscrowAdapter.Voucher memory) {
        return _voucher(amount, 1 hours);
    }

    function _voucher(uint256 amount, uint256 lifetime) private view returns (IEscrowAdapter.Voucher memory) {
        uint256 expiry = block.timestamp + lifetime;
        require(expiry <= type(uint64).max, "voucher expiry out of range");
        // forge-lint: disable-next-line(unsafe-typecast)
        return IEscrowAdapter.Voucher(amount, uint64(expiry));
    }

    function _sign(IEscrowAdapter.Channel memory ch, IEscrowAdapter.Voucher memory voucher)
        private
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(PAYER_KEY, escrow.digest(ch, voucher));
        return abi.encodePacked(r, s, v);
    }

    function _settleAndAssert(IEscrowAdapter.Channel memory ch, IEscrowAdapter.Voucher memory voucher, uint256 delta)
        private
    {
        uint256 before = _balance(ch.token, receiver);
        escrow.settle(ch, voucher, _sign(ch, voucher));
        assertEq(_balance(ch.token, receiver), before + delta, "incorrect receiver credit");
    }

    function _balance(address token, address account) private view returns (uint256) {
        return IERC20Balance(token).balanceOf(account);
    }
}
