// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IValidationHook} from '../../interfaces/IValidationHook.sol';
import {IValidationHookIntrospection, ValidationHookIntrospection} from './ValidationHookIntrospection.sol';
import {IERC1155} from '@openzeppelin/contracts/token/ERC1155/IERC1155.sol';
import {IERC165} from '@openzeppelin/contracts/utils/introspection/IERC165.sol';
import {BlockNumberish} from 'blocknumberish/src/BlockNumberish.sol';

interface ISingletonGatedERC1155ValidationHook is IValidationHookIntrospection {
    /// @notice Gate config for one auction
    /// @param tokenId The ERC1155 tokenId that the bid owner must hold
    /// @param expirationBlock The block at which the check stops. Zero means that the auction is not registered.
    struct AuctionConfig {
        uint256 tokenId;
        uint64 expirationBlock;
    }

    /// @notice Error thrown when the ERC1155 contract address is zero
    error InvalidTokenAddress();
    /// @notice Error thrown when the bid owner does not hold `tokenId`
    error NotOwnerOfERC1155Token(uint256 tokenId);
    /// @notice Error thrown when the sender of the bid is not the bid owner
    error SenderMustBeOwner();
    /// @notice Error thrown when an auction that is not registered calls `validate`
    error AuctionNotRegistered(address auction);
    /// @notice Error thrown when the auction already has a config
    error AlreadyRegistered(address auction);
    /// @notice Error thrown when the auction address has code
    error AuctionAlreadyDeployed(address auction);
    /// @notice Error thrown when `expirationBlock` is not after the current block
    error ExpirationBlockNotInFuture(uint64 expirationBlock);

    /// @notice Emitted when `registrant` registers `auction` with `tokenId` and `expirationBlock`
    event AuctionRegistered(
        address indexed auction, address indexed registrant, uint256 tokenId, uint64 expirationBlock
    );

    /// @notice The ERC1155 contract that holds the credentials
    function erc1155() external view returns (IERC1155);

    /// @notice The config of `auction`
    function configOf(address auction) external view returns (AuctionConfig memory);

    /// @notice Set the config of `auction`. Any account can call this function.
    ///         The first call for an auction sets the config, and the config cannot change after that.
    /// @dev `auction` must be a predicted address with no code.
    ///      If `register` reverts with `AlreadyRegistered`, another account registered the address first. Use a new salt.
    ///      Call `factory.create` only after the `register` transaction is confirmed.
    /// @param auction The predicted auction address
    /// @param tokenId The ERC1155 tokenId
    /// @param expirationBlock The expiration block. It must be after the current block.
    function register(address auction, uint256 tokenId, uint64 expirationBlock) external;
}

/// @notice One validation hook for many auctions. Each auction has its own ERC1155 tokenId and expiration block.
///         The ERC1155 contract is the ZKPassport credential registry, and tokenId is the ZKPassport policyId.
/// @dev The auction calls `validate`, so the hook reads the config of `msg.sender`.
contract SingletonGatedERC1155ValidationHook is
    ISingletonGatedERC1155ValidationHook,
    ValidationHookIntrospection,
    BlockNumberish
{
    /// @inheritdoc ISingletonGatedERC1155ValidationHook
    IERC1155 public immutable erc1155;

    mapping(address auction => AuctionConfig) private _configOf;

    constructor(address _erc1155) {
        if (_erc1155 == address(0)) revert InvalidTokenAddress();
        erc1155 = IERC1155(_erc1155);
    }

    /// @inheritdoc ISingletonGatedERC1155ValidationHook
    function configOf(address auction) external view returns (AuctionConfig memory) {
        return _configOf[auction];
    }

    /// @inheritdoc ISingletonGatedERC1155ValidationHook
    function register(address auction, uint256 tokenId, uint64 expirationBlock) external {
        if (auction.code.length > 0) revert AuctionAlreadyDeployed(auction);
        if (_configOf[auction].expirationBlock != 0) revert AlreadyRegistered(auction);
        if (expirationBlock <= _getBlockNumberish()) revert ExpirationBlockNotInFuture(expirationBlock);
        _configOf[auction] = AuctionConfig({tokenId: tokenId, expirationBlock: expirationBlock});
        emit AuctionRegistered(auction, msg.sender, tokenId, expirationBlock);
    }

    /// @inheritdoc IValidationHook
    /// @dev Before `expirationBlock`, the sender must be the bid owner and the owner must hold `tokenId`
    function validate(uint256, uint128, address owner, address sender, bytes calldata) external view {
        AuctionConfig storage config = _configOf[msg.sender];
        uint64 expirationBlock = config.expirationBlock;
        if (expirationBlock == 0) revert AuctionNotRegistered(msg.sender);
        if (_getBlockNumberish() >= expirationBlock) return;
        if (sender != owner) revert SenderMustBeOwner();
        if (erc1155.balanceOf(owner, config.tokenId) == 0) revert NotOwnerOfERC1155Token(config.tokenId);
    }

    /// @dev Does not claim the `IBaseERC1155ValidationHook` or `IGatedERC1155ValidationHook` interface IDs
    function supportsInterface(bytes4 _interfaceId)
        public
        view
        override(ValidationHookIntrospection, IERC165)
        returns (bool)
    {
        return super.supportsInterface(_interfaceId)
            || _interfaceId == type(ISingletonGatedERC1155ValidationHook).interfaceId;
    }
}
