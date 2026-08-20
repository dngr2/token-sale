// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TokenSale} from "./TokenSale.sol";

/// @title TokenSaleFactory
/// @notice Deploys {TokenSale} crowdsales wired with the factory's protocol fee and fee recipient,
///         and indexes deployed sales by their creator. Optionally charges a bounded flat creation
///         fee (paid in native ETH) that is forwarded to the fee recipient.
contract TokenSaleFactory is Ownable, ReentrancyGuard {
    /// @dev Upper bound for the protocol fee, in basis points (5%). Mirrors {TokenSale.MAX_FEE_BPS}.
    uint16 public constant MAX_FEE_BPS = 500;
    /// @dev Upper bound for the flat creation fee.
    uint256 public constant MAX_CREATION_FEE = 1 ether;

    /// @notice Protocol fee (basis points) applied to raised funds of sales created hereafter.
    uint16 public feeBps;
    /// @notice Recipient of protocol fees and creation fees.
    address public feeRecipient;
    /// @notice Flat creation fee charged per sale, in wei.
    uint256 public creationFee;

    /// @notice All sales deployed by this factory.
    address[] public allSales;
    /// @notice Sales indexed by their creator.
    mapping(address => address[]) public salesByCreator;

    event SaleCreated(address indexed creator, address indexed sale, address saleToken, address paymentToken);
    event FeeConfigUpdated(uint16 feeBps, address feeRecipient);
    event CreationFeeUpdated(uint256 creationFee);

    error InvalidFee();
    error InvalidRecipient();
    error IncorrectCreationFee();
    error FeeTransferFailed();

    constructor(uint16 feeBps_, address feeRecipient_) Ownable(msg.sender) {
        if (feeBps_ > MAX_FEE_BPS) revert InvalidFee();
        if (feeRecipient_ == address(0)) revert InvalidRecipient();
        feeBps = feeBps_;
        feeRecipient = feeRecipient_;
    }

    /// @notice Deploy a new sale owned by the caller, wired with the factory's current fee config.
    /// @param config Sale parameters forwarded to the {TokenSale} constructor.
    /// @return sale Address of the newly deployed sale.
    function createSale(TokenSale.SaleConfig calldata config) external payable nonReentrant returns (address sale) {
        if (msg.value != creationFee) revert IncorrectCreationFee();

        TokenSale deployed = new TokenSale(config, msg.sender, feeBps, feeRecipient);
        sale = address(deployed);

        allSales.push(sale);
        salesByCreator[msg.sender].push(sale);

        if (msg.value > 0) {
            (bool ok,) = payable(feeRecipient).call{value: msg.value}("");
            if (!ok) revert FeeTransferFailed();
        }

        emit SaleCreated(msg.sender, sale, config.saleToken, config.paymentToken);
    }

    /// @notice Number of sales created by `creator`.
    function creatorSaleCount(address creator) external view returns (uint256) {
        return salesByCreator[creator].length;
    }

    /// @notice Total number of sales created by this factory.
    function totalSales() external view returns (uint256) {
        return allSales.length;
    }

    /// @notice Owner updates the protocol fee configuration for future sales.
    function setFeeConfig(uint16 feeBps_, address feeRecipient_) external onlyOwner {
        if (feeBps_ > MAX_FEE_BPS) revert InvalidFee();
        if (feeRecipient_ == address(0)) revert InvalidRecipient();
        feeBps = feeBps_;
        feeRecipient = feeRecipient_;
        emit FeeConfigUpdated(feeBps_, feeRecipient_);
    }

    /// @notice Owner updates the flat creation fee for future sales.
    function setCreationFee(uint256 creationFee_) external onlyOwner {
        if (creationFee_ > MAX_CREATION_FEE) revert InvalidFee();
        creationFee = creationFee_;
        emit CreationFeeUpdated(creationFee_);
    }
}
