// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

/// @title TokenSale
/// @notice Fixed-price crowdsale (presale/IDO) of an ERC20 `saleToken` bought with an ERC20
///         `paymentToken`. Enforces soft/hard caps, per-wallet limits, an optional allowlist and
///         optional linear vesting on purchased tokens. If the soft cap is reached the sale
///         succeeds (buyers claim tokens, seller withdraws proceeds minus a bounded protocol fee).
///         Otherwise it fails (buyers are refunded their payment, no fee is taken).
/// @dev Payment is kept as an ERC20 (no native ETH) to avoid value-transfer edge cases. The payment
///      pull is fee-on-transfer safe: buyers are always credited the amount actually received. The
///      `saleToken` is assumed to be a standard (non fee-on-transfer, non-rebasing) ERC20.
contract TokenSale is ReentrancyGuard, Ownable {
    using SafeERC20 for IERC20;

    /// @dev Fixed-point scale for `price`. `price` is payment-token base units per `PRICE_SCALE`
    ///      sale-token base units, so tokensOut = paymentIn * PRICE_SCALE / price.
    uint256 public constant PRICE_SCALE = 1e18;

    /// @dev Upper bound for the protocol fee, in basis points (5%).
    uint16 public constant MAX_FEE_BPS = 500;

    /// @notice Immutable sale configuration.
    IERC20 public immutable saleToken;
    IERC20 public immutable paymentToken;
    uint256 public immutable price;
    uint256 public immutable softCap;
    uint256 public immutable hardCap;
    uint256 public immutable minPerWallet;
    uint256 public immutable maxPerWallet;
    uint64 public immutable startTime;
    uint64 public immutable endTime;
    uint64 public immutable vestCliff;
    uint64 public immutable vestDuration;
    bytes32 public immutable allowlistRoot;
    uint16 public immutable feeBps;
    address public immutable feeRecipient;

    /// @notice Total payment raised (actual received), in payment-token base units.
    uint256 public raised;
    /// @notice Total sale tokens sold across all buyers, in sale-token base units.
    uint256 public soldTokens;

    /// @notice Payment contributed by each buyer (actual received).
    mapping(address => uint256) public contributed;
    /// @notice Sale tokens purchased by each buyer.
    mapping(address => uint256) public purchased;
    /// @notice Sale tokens already claimed by each buyer.
    mapping(address => uint256) public claimed;
    /// @notice Whether a buyer has taken their refund (failure path).
    mapping(address => bool) public refunded;

    /// @notice Whether the seller has withdrawn proceeds (success path).
    bool public proceedsWithdrawn;
    /// @notice Whether the seller has withdrawn leftover sale tokens.
    bool public saleTokensWithdrawn;

    /// @notice Lifecycle state of the sale for frontends/integrations.
    /// @dev `Pending` before `startTime`; `Active` within the window; after `endTime` it settles to
    ///      `Succeeded` (raised >= softCap) or `Failed` (raised < softCap).
    enum SaleState {
        Pending,
        Active,
        Succeeded,
        Failed
    }

    struct SaleConfig {
        address saleToken;
        address paymentToken;
        uint256 price;
        uint256 softCap;
        uint256 hardCap;
        uint256 minPerWallet;
        uint256 maxPerWallet;
        uint64 startTime;
        uint64 endTime;
        uint64 vestCliff;
        uint64 vestDuration;
        bytes32 allowlistRoot;
    }

    event Purchased(address indexed buyer, uint256 paymentIn, uint256 tokensOut);
    event Claimed(address indexed buyer, uint256 tokens);
    event Refunded(address indexed buyer, uint256 payment);
    event ProceedsWithdrawn(address indexed seller, uint256 proceeds, uint256 fee);
    event SaleTokensWithdrawn(address indexed seller, uint256 tokens);

    error InvalidConfig();
    error NotStarted();
    error Ended();
    error NotEnded();
    error ZeroAmount();
    error NotAllowlisted();
    error BelowMinPerWallet();
    error AboveMaxPerWallet();
    error HardCapExceeded();
    error Underfunded();
    error SaleFailed();
    error SaleSucceeded();
    error NothingToClaim();
    error NothingToRefund();
    error AlreadyRefunded();
    error AlreadyWithdrawn();

    /// @param config Sale parameters.
    /// @param seller Owner of the sale; receives proceeds and leftover/unsold sale tokens.
    /// @param feeBps_ Protocol fee in basis points (<= MAX_FEE_BPS), taken from proceeds on success.
    /// @param feeRecipient_ Recipient of the protocol fee.
    constructor(SaleConfig memory config, address seller, uint16 feeBps_, address feeRecipient_) Ownable(seller) {
        if (
            config.saleToken == address(0) || config.paymentToken == address(0)
                || config.saleToken == config.paymentToken || seller == address(0) || feeRecipient_ == address(0)
        ) revert InvalidConfig();
        if (config.price == 0 || config.hardCap == 0) revert InvalidConfig();
        if (config.softCap > config.hardCap) revert InvalidConfig();
        if (config.maxPerWallet == 0 || config.minPerWallet > config.maxPerWallet) revert InvalidConfig();
        if (config.startTime < block.timestamp || config.startTime >= config.endTime) revert InvalidConfig();
        if (config.vestCliff > config.vestDuration) revert InvalidConfig();
        if (feeBps_ > MAX_FEE_BPS) revert InvalidConfig();

        saleToken = IERC20(config.saleToken);
        paymentToken = IERC20(config.paymentToken);
        price = config.price;
        softCap = config.softCap;
        hardCap = config.hardCap;
        minPerWallet = config.minPerWallet;
        maxPerWallet = config.maxPerWallet;
        startTime = config.startTime;
        endTime = config.endTime;
        vestCliff = config.vestCliff;
        vestDuration = config.vestDuration;
        allowlistRoot = config.allowlistRoot;
        feeBps = feeBps_;
        feeRecipient = feeRecipient_;
    }

    // --------------------------------------------------------------------------------------------
    // Views
    // --------------------------------------------------------------------------------------------

    /// @notice Sale tokens output for a given payment input at the fixed price.
    function tokensFor(uint256 paymentIn) public view returns (uint256) {
        return Math.mulDiv(paymentIn, PRICE_SCALE, price);
    }

    /// @notice Total sale tokens required to fully cover the hard cap; the seller must fund at least
    ///         `soldTokens` worth, and this value bounds it.
    function saleTokensForHardCap() external view returns (uint256) {
        return tokensFor(hardCap);
    }

    /// @notice True once the sale window has closed.
    function hasEnded() public view returns (bool) {
        return block.timestamp >= endTime;
    }

    /// @notice True once the sale has ended and reached its soft cap.
    function succeeded() public view returns (bool) {
        return hasEnded() && raised >= softCap;
    }

    /// @notice True once the sale has ended below its soft cap.
    function failed() public view returns (bool) {
        return hasEnded() && raised < softCap;
    }

    /// @notice Sale tokens vested for `buyer` at the current time (ignores what was already claimed).
    /// @dev Vesting starts at `endTime`. Nothing vests before `endTime + vestCliff`; thereafter it is
    ///      linear, reaching the full amount at `endTime + vestDuration`. With zero vesting params the
    ///      full amount is immediately claimable at end.
    function vestedAmount(address buyer) public view returns (uint256) {
        uint256 total = purchased[buyer];
        if (total == 0 || !hasEnded()) return 0;
        if (vestDuration == 0) return total;
        uint256 elapsed = block.timestamp - endTime;
        if (elapsed < vestCliff) return 0;
        if (elapsed >= vestDuration) return total;
        return Math.mulDiv(total, elapsed, vestDuration);
    }

    /// @notice Sale tokens currently claimable by `buyer` (vested minus already claimed).
    function claimable(address buyer) public view returns (uint256) {
        if (!succeeded()) return 0;
        return vestedAmount(buyer) - claimed[buyer];
    }

    /// @notice Payment currently refundable to `buyer` (their contribution on a failed sale, else 0).
    function refundable(address buyer) public view returns (uint256) {
        if (!failed() || refunded[buyer]) return 0;
        return contributed[buyer];
    }

    /// @notice Current lifecycle state of the sale.
    function saleState() public view returns (SaleState) {
        if (block.timestamp < startTime) return SaleState.Pending;
        if (!hasEnded()) return SaleState.Active;
        return raised >= softCap ? SaleState.Succeeded : SaleState.Failed;
    }

    /// @notice Bundled per-buyer view for frontends.
    /// @return contributed_ Payment contributed by `buyer`.
    /// @return purchased_ Sale tokens purchased by `buyer`.
    /// @return claimed_ Sale tokens already claimed by `buyer`.
    /// @return claimable_ Sale tokens currently claimable (success path).
    /// @return refundable_ Payment currently refundable (failure path).
    function userInfo(address buyer)
        external
        view
        returns (uint256 contributed_, uint256 purchased_, uint256 claimed_, uint256 claimable_, uint256 refundable_)
    {
        return (contributed[buyer], purchased[buyer], claimed[buyer], claimable(buyer), refundable(buyer));
    }

    // --------------------------------------------------------------------------------------------
    // Buy
    // --------------------------------------------------------------------------------------------

    /// @notice Buy sale tokens by paying `paymentAmount` of the payment token during the sale window.
    /// @dev Fee-on-transfer safe: the buyer is credited the amount actually received. A purchase that
    ///      would push `raised` past the hard cap reverts (it is not partially filled). The seller must
    ///      have funded enough sale tokens to cover the purchase, otherwise the buy reverts.
    /// @param paymentAmount Payment-token amount to spend (nominal; actual credited amount may be lower
    ///        for fee-on-transfer tokens).
    /// @param proof Merkle proof for the caller; ignored when no allowlist is configured.
    function buy(uint256 paymentAmount, bytes32[] calldata proof) external nonReentrant {
        if (block.timestamp < startTime) revert NotStarted();
        if (hasEnded()) revert Ended();
        if (paymentAmount == 0) revert ZeroAmount();

        if (allowlistRoot != bytes32(0)) {
            bytes32 leaf = keccak256(abi.encodePacked(msg.sender));
            if (!MerkleProof.verify(proof, allowlistRoot, leaf)) revert NotAllowlisted();
        }

        // Fee-on-transfer safe pull: credit the delta actually received.
        uint256 balBefore = paymentToken.balanceOf(address(this));
        paymentToken.safeTransferFrom(msg.sender, address(this), paymentAmount);
        uint256 received = paymentToken.balanceOf(address(this)) - balBefore;
        if (received == 0) revert ZeroAmount();

        uint256 newContributed = contributed[msg.sender] + received;
        if (newContributed < minPerWallet) revert BelowMinPerWallet();
        if (newContributed > maxPerWallet) revert AboveMaxPerWallet();

        uint256 newRaised = raised + received;
        if (newRaised > hardCap) revert HardCapExceeded();

        uint256 tokensOut = tokensFor(received);
        // Guard against dust buys that round to zero sale tokens: the buyer would pay yet receive
        // nothing (and could never claim it). Reject instead of silently taking the payment.
        if (tokensOut == 0) revert ZeroAmount();
        uint256 newSold = soldTokens + tokensOut;
        if (saleToken.balanceOf(address(this)) < newSold) revert Underfunded();

        contributed[msg.sender] = newContributed;
        purchased[msg.sender] += tokensOut;
        raised = newRaised;
        soldTokens = newSold;

        emit Purchased(msg.sender, received, tokensOut);
    }

    // --------------------------------------------------------------------------------------------
    // Success path
    // --------------------------------------------------------------------------------------------

    /// @notice Claim vested sale tokens after a successful sale.
    function claim() external nonReentrant {
        _claim(msg.sender);
    }

    /// @notice Claim vested sale tokens on behalf of `buyer`, delivering them to `buyer`.
    /// @dev Permissionless: anyone can pay gas to push a buyer's vested tokens to them, but the
    ///      tokens (and the `claimed` credit) always accrue to `buyer`, never to the caller. Useful
    ///      for automated / batched distribution without giving up the buyer's custody.
    function claimFor(address buyer) external nonReentrant {
        _claim(buyer);
    }

    /// @dev Shared claim logic. Vested-minus-claimed tokens are sent to `buyer`. CEI + nonReentrant.
    function _claim(address buyer) internal {
        if (!hasEnded()) revert NotEnded();
        if (!succeeded()) revert SaleFailed();

        uint256 alreadyClaimed = claimed[buyer];
        uint256 amount = vestedAmount(buyer) - alreadyClaimed;
        if (amount == 0) revert NothingToClaim();

        claimed[buyer] = alreadyClaimed + amount;
        saleToken.safeTransfer(buyer, amount);

        emit Claimed(buyer, amount);
    }

    /// @notice Seller withdraws raised proceeds minus the protocol fee after a successful sale.
    /// @dev The protocol fee is sent to `feeRecipient`; the remainder goes to the seller. Callable once.
    function withdrawProceeds() external nonReentrant onlyOwner {
        if (!hasEnded()) revert NotEnded();
        if (!succeeded()) revert SaleFailed();
        if (proceedsWithdrawn) revert AlreadyWithdrawn();

        proceedsWithdrawn = true;

        uint256 fee = Math.mulDiv(raised, feeBps, 10_000);
        uint256 proceeds = raised - fee;

        if (fee > 0) paymentToken.safeTransfer(feeRecipient, fee);
        paymentToken.safeTransfer(owner(), proceeds);

        emit ProceedsWithdrawn(owner(), proceeds, fee);
    }

    // --------------------------------------------------------------------------------------------
    // Failure path
    // --------------------------------------------------------------------------------------------

    /// @notice Refund a buyer's payment after a failed sale.
    function refund() external nonReentrant {
        if (!hasEnded()) revert NotEnded();
        if (!failed()) revert SaleSucceeded();
        if (refunded[msg.sender]) revert AlreadyRefunded();

        uint256 amount = contributed[msg.sender];
        if (amount == 0) revert NothingToRefund();

        refunded[msg.sender] = true;
        paymentToken.safeTransfer(msg.sender, amount);

        emit Refunded(msg.sender, amount);
    }

    // --------------------------------------------------------------------------------------------
    // Seller sale-token recovery
    // --------------------------------------------------------------------------------------------

    /// @notice Seller withdraws sale tokens the sale does not owe to buyers.
    /// @dev On success this is the unsold remainder (funded balance minus tokens still owed to buyers).
    ///      On failure the sale owes nothing, so the seller recovers the full sale-token balance.
    ///      Callable once, only after the sale has ended.
    function withdrawSaleTokens() external nonReentrant onlyOwner {
        if (!hasEnded()) revert NotEnded();
        if (saleTokensWithdrawn) revert AlreadyWithdrawn();

        saleTokensWithdrawn = true;

        uint256 balance = saleToken.balanceOf(address(this));
        uint256 owed = succeeded() ? soldTokens : 0;
        uint256 amount = balance - owed;
        if (amount == 0) revert NothingToClaim();

        saleToken.safeTransfer(owner(), amount);

        emit SaleTokensWithdrawn(owner(), amount);
    }
}
