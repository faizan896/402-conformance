// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @notice What an escrow implementation provides to be checked by the suite.
/// The adapter owns deployment, channel setup and voucher encoding, so the
/// suite never needs to know the escrow's ABI.
interface IEscrowAdapter {
    struct Channel {
        bytes32 id;
        address payer;
        address receiver;
        address token;
        uint256 deposit;
    }

    struct Voucher {
        uint256 cumulativeAmount;
        uint64 validUntil;
    }

    struct Capabilities {
        /// Vouchers carry an expiry the escrow enforces.
        bool expiry;
        /// Seconds between the payer asking to close and being able to withdraw.
        uint256 closeDelay;
    }

    function name() external view returns (string memory);

    function capabilities() external view returns (Capabilities memory);

    /// Deploy fresh state. Called once per check.
    function deploy() external;

    /// Fund `payer` with `deposit` tokens and open a channel to `receiver`.
    /// `salt` lets the suite open several channels between the same parties.
    function openChannel(address payer, address receiver, uint256 deposit, uint256 salt)
        external
        returns (Channel memory);

    /// The 32-byte digest the payer signs for `v` on `ch`.
    function digest(Channel calldata ch, Voucher calldata v) external view returns (bytes32);

    /// Submit `v` with raw signature bytes as the receiver. Must revert if rejected.
    function settle(Channel calldata ch, Voucher calldata v, bytes calldata signature) external;

    /// Payer starts the close path.
    function requestClose(Channel calldata ch) external;

    /// Payer withdraws whatever the escrow returns once the close delay has passed.
    function withdraw(Channel calldata ch) external;
}
