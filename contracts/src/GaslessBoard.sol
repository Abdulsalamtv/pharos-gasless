// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title GaslessBoard
/// @notice Minimal demo target: a message board anyone can post to — the
/// call the gasless demo sponsors. Kept deliberately tiny so the demo is
/// about the sponsorship, not the app.
/// @dev EIP-2771-style sender forwarding: when called through the
/// GaslessExecutor (the trusted forwarder), the real user address is
/// appended to the calldata and `_msgSender()` returns it, so posts are
/// attributed to the gasless user, not to the executor/relayer.
contract GaslessBoard {
    address public immutable trustedForwarder;

    struct Post {
        address author;
        string message;
        uint256 timestamp;
    }

    Post[] public posts;
    uint256 public counter;

    event Posted(address indexed author, uint256 indexed postId, string message);
    event Incremented(address indexed caller, uint256 counter);

    constructor(address _trustedForwarder) {
        trustedForwarder = _trustedForwarder;
    }

    function _msgSender() internal view returns (address) {
        if (msg.sender == trustedForwarder && msg.data.length >= 20) {
            return address(bytes20(msg.data[msg.data.length - 20:]));
        }
        return msg.sender;
    }

    /// @notice Post a message to the board.
    function post(string calldata message) external returns (uint256 postId) {
        require(bytes(message).length > 0, "empty message");
        require(bytes(message).length <= 280, "message too long");
        postId = posts.length;
        posts.push(Post({author: _msgSender(), message: message, timestamp: block.timestamp}));
        emit Posted(_msgSender(), postId, message);
    }

    /// @notice Increment the counter (cheapest possible sponsored call).
    function increment() external returns (uint256) {
        counter += 1;
        emit Incremented(_msgSender(), counter);
        return counter;
    }

    function postCount() external view returns (uint256) {
        return posts.length;
    }

    function getPost(uint256 postId) external view returns (address author, string memory message, uint256 timestamp) {
        Post storage p = posts[postId];
        return (p.author, p.message, p.timestamp);
    }
}
