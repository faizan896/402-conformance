// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {MockERC20} from "./MockERC20.sol";

/// @notice Minimal cumulative-voucher payment channel. With Flaw.None it is the
/// reference the suite is expected to pass on. Every other Flaw removes exactly
/// one safeguard, so the suite can prove that the matching check catches it.
contract ReferenceEscrow {
    enum Flaw {
        None,
        Replay,
        Overspend,
        Malleable,
        NoChannelBinding,
        NoChainBinding,
        NoExpiry,
        AnySigner,
        OverRefund,
        NoChallengeWindow
    }

    struct Channel {
        address payer;
        address receiver;
        MockERC20 token;
        uint256 deposit;
        uint256 settled;
        uint256 closeAt;
    }

    error NotReceiver();
    error NotPayer();
    error Expired();
    error InvalidSignature();
    error NotIncreasing();
    error ExceedsDeposit();
    error Closed();
    error TooEarly();

    uint256 public constant CLOSE_DELAY = 1 days;
    bytes32 public constant VOUCHER_TYPEHASH =
        keccak256("Voucher(bytes32 channelId,uint256 cumulativeAmount,uint64 validUntil)");
    uint256 private constant HALF_N = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    Flaw public immutable flaw;
    mapping(bytes32 => Channel) public channels;

    constructor(Flaw flaw_) {
        flaw = flaw_;
    }

    function open(address receiver, MockERC20 token, uint256 amount, uint256 salt) external returns (bytes32 id) {
        id = keccak256(abi.encode(msg.sender, receiver, token, salt));
        require(channels[id].payer == address(0), "exists");
        token.transferFrom(msg.sender, address(this), amount);
        channels[id] = Channel(msg.sender, receiver, token, amount, 0, 0);
    }

    function domainSeparator() public view returns (bytes32) {
        uint256 chainId = flaw == Flaw.NoChainBinding ? 0 : block.chainid;
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("ReferenceEscrow"),
                keccak256("1"),
                chainId,
                address(this)
            )
        );
    }

    function voucherDigest(bytes32 id, uint256 cumulativeAmount, uint64 validUntil) public view returns (bytes32) {
        bytes32 bound = flaw == Flaw.NoChannelBinding ? bytes32(0) : id;
        bytes32 structHash = keccak256(abi.encode(VOUCHER_TYPEHASH, bound, cumulativeAmount, validUntil));
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }

    function settle(bytes32 id, uint256 cumulativeAmount, uint64 validUntil, bytes calldata sig) external {
        Channel storage c = channels[id];
        if (msg.sender != c.receiver) revert NotReceiver();
        if (c.closeAt != 0 && block.timestamp >= c.closeAt) revert Closed();
        if (flaw != Flaw.NoExpiry && block.timestamp > validUntil) revert Expired();
        address signer = _recover(voucherDigest(id, cumulativeAmount, validUntil), sig);
        if (flaw != Flaw.AnySigner && signer != c.payer) revert InvalidSignature();
        if (signer == address(0)) revert InvalidSignature();

        uint256 owed;
        if (flaw == Flaw.Replay) {
            owed = cumulativeAmount;
            c.settled += cumulativeAmount;
        } else {
            if (cumulativeAmount <= c.settled) revert NotIncreasing();
            owed = cumulativeAmount - c.settled;
            c.settled = cumulativeAmount;
        }
        if (flaw != Flaw.Overspend && c.settled > c.deposit) revert ExceedsDeposit();
        c.token.transfer(c.receiver, owed);
    }

    function requestClose(bytes32 id) external {
        Channel storage c = channels[id];
        if (msg.sender != c.payer) revert NotPayer();
        if (c.closeAt != 0) revert Closed();
        c.closeAt = block.timestamp + (flaw == Flaw.NoChallengeWindow ? 0 : CLOSE_DELAY);
    }

    function withdraw(bytes32 id) external {
        Channel storage c = channels[id];
        if (msg.sender != c.payer) revert NotPayer();
        if (c.closeAt == 0 || block.timestamp < c.closeAt) revert TooEarly();
        uint256 refund = flaw == Flaw.OverRefund ? c.deposit : c.deposit - c.settled;
        c.deposit = c.settled;
        if (refund > 0) c.token.transfer(c.payer, refund);
    }

    function _recover(bytes32 digest, bytes calldata sig) internal view returns (address) {
        if (sig.length != 65) return address(0);
        bytes32 r = bytes32(sig[0:32]);
        bytes32 s = bytes32(sig[32:64]);
        uint8 v = uint8(sig[64]);
        if (flaw != Flaw.Malleable) {
            if (uint256(s) > HALF_N) return address(0);
            if (v != 27 && v != 28) return address(0);
        } else if (v < 27) {
            v += 27;
        }
        return ecrecover(digest, v, r, s);
    }
}
