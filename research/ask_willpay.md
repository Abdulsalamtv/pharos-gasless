# How do sponsored transactions and willPay policy contracts work on Pharos Atlantic Testnet? What are the function names and interfaces?

## What the Atlantic Testnet docs cover

The Pharos docs describe **x402 payments**, not a gas-sponsorship system. In the documented x402 flow, a server returns payment requirements; the client signs a payment payload; a facilitator can verify it and submit settlement on-chain. That is a pay-to-access flow, not documented gas sponsorship. The docs do **not** describe `willPay` policy contracts, their function names or ABI, or quota-protection rules. See [x402 Atlantic Testnet](https://docs.pharos.xyz/developer-guide/x402/x402-atlantic-testnet.md) and the [x402](https://docs.pharos.xyz/developer-guide/x402.md).

For the documented x402 setup, Atlantic Testnet uses chain ID **688689** (`eip155:688689`). The guide’s test USDC address is `0xE0BE08c77f415F577A1B3A9aD7a1Df1479564ec8`; it explicitly notes this is **not an official address**.

## Documented function names and interfaces

| Component        | Names and interface shown in the guide                                                                                                                                                                                                                                               |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Express server   | `new HTTPFacilitatorClient({ url: facilitatorUrl })`; `new x402ResourceServer(facilitatorClient)`; `new ExactEvmScheme()`; `evmScheme.registerMoneyParser(async (amount: number, network: string) => …)`; `resourceServer.register("eip155:688689", evmScheme)`                      |
| Route protection | `paymentMiddleware(requirements, resourceServer)`, where the requirements map can specify `scheme: "exact"`, `price`, `network: "eip155:688689"`, `payTo`, `description`, and `mimeType` for a route                                                                                 |
| Client           | `new x402Client()`; `client.register("eip155:688689", new ExactEvmScheme(signer))`; `wrapFetchWithPayment(fetch, client)`; `decodePaymentResponseHeader(header)`                                                                                                                     |
| Facilitator      | `new x402Facilitator()`; `facilitator.register("eip155:688689", new ExactEvmScheme(signer, { deployERC4337WithEIP6492: true }))`; `facilitator.verify(paymentPayload, paymentRequirements)`; `facilitator.settle(paymentPayload, paymentRequirements)`; `facilitator.getSupported()` |

The example exposes these HTTP endpoints:

* `POST /verify` — accepts `{ paymentPayload, paymentRequirements }` and calls `facilitator.verify(...)`.
* `POST /settle` — accepts the same fields and calls `facilitator.settle(...)`.
* `GET /supported` — returns `facilitator.getSupported()`.

The docs show `deployERC4337WithEIP6492: true` as a facilitator scheme option, but don’t explain it as gas sponsorship or give a sponsorship/policy ABI. They also don’t specify a `willPay` function, contract interface, or quota mechanism, so those details can’t be supplied from this documentation.

# Sources:

- [x402](https://docs.pharos.xyz/developer-guide/x402.md)
- [x402 Atlantic Testnet](https://docs.pharos.xyz/developer-guide/x402/x402-atlantic-testnet.md)

