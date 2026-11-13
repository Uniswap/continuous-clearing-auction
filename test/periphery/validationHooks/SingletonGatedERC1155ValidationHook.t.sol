// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import {IERC165} from '@openzeppelin/contracts/utils/introspection/IERC165.sol';
import {Test} from 'forge-std/Test.sol';
import {MockERC1155} from 'lib/solady/test/utils/mocks/MockERC1155.sol';
import {ContinuousClearingAuctionFactory} from 'src/ContinuousClearingAuctionFactory.sol';
import {AuctionParameters, IContinuousClearingAuction} from 'src/interfaces/IContinuousClearingAuction.sol';
import {IValidationHook} from 'src/interfaces/IValidationHook.sol';
import {FixedPoint96} from 'src/libraries/FixedPoint96.sol';
import {ValidationHookLib} from 'src/libraries/ValidationHookLib.sol';
import {IBaseERC1155ValidationHook} from 'src/periphery/validationHooks/BaseERC1155ValidationHook.sol';
import {IGatedERC1155ValidationHook} from 'src/periphery/validationHooks/GatedERC1155ValidationHook.sol';
import {
    ISingletonGatedERC1155ValidationHook,
    SingletonGatedERC1155ValidationHook
} from 'src/periphery/validationHooks/SingletonGatedERC1155ValidationHook.sol';
import {AuctionParamsBuilder} from 'test/utils/AuctionParamsBuilder.sol';
import {AuctionStepsBuilder} from 'test/utils/AuctionStepsBuilder.sol';
import {MockToken} from 'test/utils/MockToken.sol';

contract SingletonGatedERC1155ValidationHookTest is Test {
    using AuctionParamsBuilder for AuctionParameters;
    using AuctionStepsBuilder for bytes;

    uint256 constant POLICY_ID = 7;
    uint256 constant FLOOR_PRICE = 1000 << FixedPoint96.RESOLUTION;
    uint256 constant TICK_SPACING = 100 << FixedPoint96.RESOLUTION;
    uint128 constant TOTAL_SUPPLY = 1000e18;
    uint24 constant MPS_PER_BLOCK = 100_000;
    uint40 constant STEP_BLOCKS = 100;

    SingletonGatedERC1155ValidationHook hook;
    MockERC1155 registry;
    address auction = makeAddr('auction');
    address bidder = makeAddr('bidder');

    function setUp() public {
        registry = new MockERC1155();
        hook = new SingletonGatedERC1155ValidationHook(address(registry));
    }

    function _validate(address caller, address owner, address sender) internal {
        vm.prank(caller);
        hook.validate(0, 0, owner, sender, '');
    }

    function test_constructor_whenErc1155IsZeroAddress_reverts() public {
        vm.expectRevert(ISingletonGatedERC1155ValidationHook.InvalidTokenAddress.selector);
        new SingletonGatedERC1155ValidationHook(address(0));
    }

    function test_supportsInterface_claimsOnlySingletonInterfaces() public view {
        assertTrue(hook.supportsInterface(type(IERC165).interfaceId));
        assertTrue(hook.supportsInterface(type(IValidationHook).interfaceId));
        assertTrue(hook.supportsInterface(type(ISingletonGatedERC1155ValidationHook).interfaceId));
        assertFalse(hook.supportsInterface(type(IBaseERC1155ValidationHook).interfaceId));
        assertFalse(hook.supportsInterface(type(IGatedERC1155ValidationHook).interfaceId));
        assertFalse(hook.supportsInterface(bytes4(keccak256('not_supported'))));
    }

    function test_register_storesConfigAndEmits(uint256 tokenId, uint64 expirationBlock) public {
        vm.assume(expirationBlock > block.number);
        address registrant = makeAddr('registrant');
        vm.expectEmit(address(hook));
        emit ISingletonGatedERC1155ValidationHook.AuctionRegistered(auction, registrant, tokenId, expirationBlock);
        vm.prank(registrant);
        hook.register(auction, tokenId, expirationBlock);
        ISingletonGatedERC1155ValidationHook.AuctionConfig memory config = hook.configOf(auction);
        assertEq(config.tokenId, tokenId);
        assertEq(config.expirationBlock, expirationBlock);
    }

    function test_register_whenAlreadyRegistered_reverts() public {
        hook.register(auction, POLICY_ID, type(uint64).max);
        vm.expectRevert(
            abi.encodeWithSelector(ISingletonGatedERC1155ValidationHook.AlreadyRegistered.selector, auction)
        );
        hook.register(auction, POLICY_ID + 1, type(uint64).max);
    }

    function test_register_whenExpirationBlockNotInFuture_reverts(uint64 blockNumber, uint64 expirationBlock) public {
        vm.roll(blockNumber);
        expirationBlock = uint64(bound(expirationBlock, 0, blockNumber));
        vm.expectRevert(
            abi.encodeWithSelector(
                ISingletonGatedERC1155ValidationHook.ExpirationBlockNotInFuture.selector, expirationBlock
            )
        );
        hook.register(auction, POLICY_ID, expirationBlock);
    }

    function test_validate_whenNotRegistered_reverts() public {
        vm.expectRevert(
            abi.encodeWithSelector(ISingletonGatedERC1155ValidationHook.AuctionNotRegistered.selector, auction)
        );
        _validate(auction, bidder, bidder);
    }

    function test_validate_whenSenderIsNotOwner_reverts() public {
        hook.register(auction, POLICY_ID, type(uint64).max);
        registry.mint(bidder, POLICY_ID, 1, '');
        vm.expectRevert(ISingletonGatedERC1155ValidationHook.SenderMustBeOwner.selector);
        _validate(auction, bidder, makeAddr('router'));
    }

    function test_validate_whenOwnerDoesNotHoldTokenId_reverts() public {
        hook.register(auction, POLICY_ID, type(uint64).max);
        registry.mint(bidder, POLICY_ID + 1, 1, '');
        vm.expectRevert(
            abi.encodeWithSelector(ISingletonGatedERC1155ValidationHook.NotOwnerOfERC1155Token.selector, POLICY_ID)
        );
        _validate(auction, bidder, bidder);
    }

    function test_validate_whenOwnerHoldsTokenId_succeeds() public {
        hook.register(auction, POLICY_ID, type(uint64).max);
        registry.mint(bidder, POLICY_ID, 1, '');
        _validate(auction, bidder, bidder);
    }

    function test_validate_atOrAfterExpirationBlock_skipsCheck(uint64 expirationBlock, uint64 blockNumber) public {
        vm.assume(expirationBlock > block.number);
        vm.assume(blockNumber >= expirationBlock);
        hook.register(auction, POLICY_ID, expirationBlock);
        vm.roll(blockNumber);
        _validate(auction, bidder, makeAddr('router'));
    }

    function test_validate_withTwoAuctions_usesConfigOfCaller() public {
        address otherAuction = makeAddr('otherAuction');
        hook.register(auction, POLICY_ID, type(uint64).max);
        hook.register(otherAuction, POLICY_ID + 1, type(uint64).max);
        registry.mint(bidder, POLICY_ID, 1, '');
        _validate(auction, bidder, bidder);
        vm.expectRevert(
            abi.encodeWithSelector(ISingletonGatedERC1155ValidationHook.NotOwnerOfERC1155Token.selector, POLICY_ID + 1)
        );
        _validate(otherAuction, bidder, bidder);
    }

    function test_register_whenAuctionHasCode_reverts() public {
        vm.etch(auction, hex'00');
        vm.expectRevert(
            abi.encodeWithSelector(ISingletonGatedERC1155ValidationHook.AuctionAlreadyDeployed.selector, auction)
        );
        hook.register(auction, POLICY_ID, type(uint64).max);
    }

    function test_submitBid_whenRegisteredBeforeFactoryCreate_gatesBids() public {
        ContinuousClearingAuctionFactory factory = new ContinuousClearingAuctionFactory(address(0));
        MockToken token = new MockToken();
        address recipient = makeAddr('recipient');
        bytes memory configData = abi.encode(
            AuctionParamsBuilder.init()
                .withFloorPrice(FLOOR_PRICE)
                .withTickSpacing(TICK_SPACING)
                .withValidationHook(address(hook))
                .withTokensRecipient(recipient)
                .withFundsRecipient(recipient)
                .withStartBlock(block.number + 1)
                .withEndBlock(block.number + 1 + STEP_BLOCKS)
                .withClaimBlock(block.number + 1 + STEP_BLOCKS)
                .withAuctionStepsData(AuctionStepsBuilder.init().addStep(MPS_PER_BLOCK, STEP_BLOCKS))
        );
        IContinuousClearingAuction predicted = IContinuousClearingAuction(
            address(factory.getAddress(address(token), TOTAL_SUPPLY, configData, bytes32(0), address(this)))
        );

        hook.register(address(predicted), POLICY_ID, type(uint64).max);
        factory.create(address(token), TOTAL_SUPPLY, configData, bytes32(0));

        token.mint(address(predicted), TOTAL_SUPPLY);
        predicted.onTokensReceived();
        vm.roll(block.number + 1);

        registry.mint(bidder, POLICY_ID, 1, '');
        hoax(bidder, 1);
        predicted.submitBid{value: 1}(FLOOR_PRICE + TICK_SPACING, 1, bidder, '');

        address outsider = makeAddr('outsider');
        vm.expectRevert(
            abi.encodeWithSelector(
                ValidationHookLib.ValidationHookCallFailed.selector,
                abi.encodeWithSelector(ISingletonGatedERC1155ValidationHook.NotOwnerOfERC1155Token.selector, POLICY_ID)
            )
        );
        hoax(outsider, 1);
        predicted.submitBid{value: 1}(FLOOR_PRICE + TICK_SPACING, 1, outsider, '');
    }
}
