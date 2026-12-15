import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { createInterface } from "node:readline";
import test from "node:test";
import { BATCH_SETTLEMENT_ADDRESS } from "@x402/evm";
import { batchSettlementABI } from "@x402/evm/batch-settlement";
import {
  computeChannelId,
  readChannelBalanceAndTotalClaimed,
  signVoucher,
} from "@x402/evm/batch-settlement/client";
import {
  createTestClient,
  getContract,
  hashTypedData,
  http,
  parseEther,
  publicActions,
  toHex,
  walletActions,
} from "viem";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import { foundry } from "viem/chains";

async function startAnvil(t) {
  const node = spawn(
    "anvil",
    [
      "--host",
      "127.0.0.1",
      "--port",
      "0",
      "--accounts",
      "0",
      "--chain-id",
      String(foundry.id),
      "--hardfork",
      "prague",
      "--color",
      "never",
    ],
    { stdio: ["ignore", "pipe", "inherit"] },
  );
  t.after(async () => {
    if (node.kill()) await once(node, "exit");
  });
  await once(node, "spawn");
  const lines = createInterface({ input: node.stdout, signal: AbortSignal.timeout(10_000) });
  for await (const line of lines) {
    const match = line.match(/^Listening on 127\.0\.0\.1:(\d+)$/);
    if (!match) continue;
    node.stdout.resume();
    return createTestClient({
      chain: foundry,
      mode: "anvil",
      transport: http(`http://127.0.0.1:${match[1]}`),
      cacheTime: 0,
      pollingInterval: 50,
    })
      .extend(publicActions)
      .extend(walletActions);
  }
  throw new Error("Local Anvil did not start");
}

async function mined(client, transaction) {
  const receipt = await client.waitForTransactionReceipt({ hash: await transaction });
  assert.equal(receipt.status, "success", `transaction ${receipt.transactionHash}`);
  return receipt;
}

async function deploy(client, account, name, args = [], source = name) {
  const { abi, bytecode } = JSON.parse(await readFile(`out/${source}.sol/${name}.json`, "utf8"));
  const receipt = await mined(
    client,
    client.deployContract({
      abi,
      bytecode: bytecode.object,
      account,
      args,
    }),
  );
  assert.ok(receipt.contractAddress, `deployment of ${name}`);
  return getContract({ address: receipt.contractAddress, abi, client });
}

async function setupChannel(t) {
  const client = await startAnvil(t);
  const payer = privateKeyToAccount(generatePrivateKey());
  const receiver = privateKeyToAccount(generatePrivateKey());
  for (const { address } of [payer, receiver]) {
    await client.setBalance({ address, value: parseEther("1") });
  }

  // The SDK fixes the verifying contract in its EIP-712 domain. Copy the
  // constructor-initialized runtime to that address on this empty chain.
  const implementation = await deploy(client, payer, "x402BatchSettlement");
  const bytecode = await client.getCode({ address: implementation.address });
  assert.ok(bytecode && bytecode !== "0x");
  await client.setCode({ address: BATCH_SETTLEMENT_ADDRESS, bytecode });
  const settlement = getContract({
    address: BATCH_SETTLEMENT_ADDRESS,
    abi: batchSettlementABI,
    client,
  });
  const collector = await deploy(
    client,
    payer,
    "TestDepositCollector",
    [settlement.address],
    "X402Adapter",
  );
  const token = await deploy(client, payer, "MockERC20");
  const network = `eip155:${await client.getChainId()}`;
  const channel = {
    payer: payer.address,
    payerAuthorizer: payer.address,
    receiver: receiver.address,
    receiverAuthorizer: receiver.address,
    token: token.address,
    withdrawDelay: 86400,
    salt: toHex(1, { size: 32 }),
  };
  const channelId = computeChannelId(channel, network);
  assert.equal(channelId, await settlement.read.getChannelId([channel]), "SDK channel ID");
  return { client, payer, receiver, settlement, collector, token, network, channel, channelId };
}

test(
  "x402 SDK cumulative vouchers settle and the unused deposit returns to the payer",
  { timeout: 60_000 },
  async (t) => {
    const { client, payer, receiver, settlement, collector, token, network, channel, channelId } =
      await setupChannel(t);
    const deposit = 1_000_000n;
    const balance = (address) => token.read.balanceOf([address]);
    const pay = { account: payer };
    const receive = { account: receiver };
    await mined(client, token.write.mint([payer.address, deposit], pay));
    await mined(client, token.write.approve([collector.address, deposit], pay));
    await mined(client, settlement.write.deposit([channel, deposit, collector.address, "0x"], pay));
    assert.equal(await balance(payer.address), 0n);
    assert.equal(await balance(settlement.address), deposit);

    let paid = 0n;
    for (const amount of [250_000n, 600_000n]) {
      const digest = await settlement.read.getVoucherDigest([channelId, amount]);
      const signer = {
        address: payer.address,
        signTypedData(data) {
          assert.equal(hashTypedData(data), digest, "SDK voucher digest");
          return payer.signTypedData(data);
        },
      };
      const voucher = await signVoucher(signer, channelId, amount.toString(), network);
      assert.equal(voucher.channelId, channelId);
      assert.equal(voucher.maxClaimableAmount, amount.toString());
      const claim = {
        voucher: { channel, maxClaimableAmount: BigInt(voucher.maxClaimableAmount) },
        signature: voucher.signature,
        totalClaimed: amount,
      };
      await mined(client, settlement.write.claim([[claim]], receive));
      assert.deepEqual(await readChannelBalanceAndTotalClaimed(client, channelId), [deposit, amount]);
      assert.equal(await balance(receiver.address), paid, "claim only records credit");
      await mined(client, settlement.write.settle([receiver.address, token.address], receive));
      assert.equal(await balance(receiver.address), amount, "cumulative receiver payment");
      assert.equal(await balance(settlement.address), deposit - amount, "remaining escrow");
      t.diagnostic(`claimed ${amount}; receiver gained ${amount - paid} base units`);
      paid = amount;
    }

    await mined(client, settlement.write.initiateWithdraw([channel, deposit - paid], pay));
    await client.increaseTime({ seconds: channel.withdrawDelay });
    await client.mine({ blocks: 1 });
    await mined(client, settlement.write.finalizeWithdraw([channel], pay));
    assert.equal(await balance(payer.address), deposit - paid, "unused funds refunded");
    assert.equal(await balance(receiver.address), paid);
    assert.equal(await balance(settlement.address), 0n);
    t.diagnostic(`refunded ${deposit - paid}; escrow empty`);
  },
);
