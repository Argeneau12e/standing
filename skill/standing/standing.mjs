#!/usr/bin/env node
// Standing helper. Read-only checks plus a calldata builder.
// It never signs, never sends, and never asks for a key. Needs Node 18 or newer.

const STANDING = '0x2566053bb9985117A060828B2B92D67fecdd2Bd6';
const STANDING_L = STANDING.toLowerCase();
const PIN = {
  agentId: '0x60b9262456de011f7d15a54cdd8c48baaa8b022f',
  reputation: '0x8004baa17c55a88189ae136b182e5fda19de9b63',
};
const FEEDS = [
  ['BTC', '0x264990fbd0a4796a3e3d8e37c4d5f87a3aca5ebf'],
  ['ETH', '0x9ef1b8c0e4f7dc8bf5719ea496883dc6401d5b2e'],
  ['BNB', '0x0567f2323251f0aab15c8dfb1967e4e8a7d42aee'],
];
const RPCS = ['https://bsc-dataseed.bnbchain.org', 'https://bsc-rpc.publicnode.com'];
const SUBMIT_WINDOW = 12n * 3600n;
const ROUND_LENGTH = 24n * 3600n;

async function rpc(method, params) {
  let last;
  for (const url of RPCS) {
    try {
      const res = await fetch(url, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
      });
      const j = await res.json();
      if (j.error) throw new Error(j.error.message);
      return j.result;
    } catch (e) {
      last = e;
    }
  }
  throw last;
}

const call = (to, data) => rpc('eth_call', [{ to, data }, 'latest']);
const words = (hex) => {
  const h = hex.slice(2);
  const out = [];
  for (let i = 0; i < h.length; i += 64) out.push(BigInt('0x' + h.slice(i, i + 64)));
  return out;
};
const sgn = (x) => BigInt.asIntN(256, x);
const enc = (n) => BigInt(n).toString(16).padStart(64, '0');
const encAddr = (a) => a.toLowerCase().replace('0x', '').padStart(64, '0');
const asAddr = (w) => '0x' + w.toString(16).padStart(40, '0');
const isAddr = (a) => /^0x[0-9a-fA-F]{40}$/.test(a || '');
const fmtTime = (s) => new Date(Number(s) * 1000).toISOString().replace('.000Z', 'Z');

async function pinCheck() {
  const a = asAddr(words(await call(STANDING, '0xe905182a'))[0]);
  const r = asAddr(words(await call(STANDING, '0x67d48f66'))[0]);
  if (a !== PIN.agentId || r !== PIN.reputation) {
    throw new Error('Pinned address check FAILED. This is not the expected Standing contract. Stop.');
  }
}

async function currentRound() {
  const count = words(await call(STANDING, '0x127f0b3f'))[0];
  if (count === 0n) return null;
  const w = words(await call(STANDING, '0x427f0b00' + enc(count)));
  return {
    id: count,
    openedAt: w[0],
    status: Number(w[1]),
    open: [sgn(w[2]), sgn(w[3]), sgn(w[4])],
  };
}

async function livePrices() {
  const out = [];
  for (const [, addr] of FEEDS) {
    const w = words(await call(addr, '0xfeaf968c'));
    out.push({ price: sgn(w[1]), updatedAt: w[3] });
  }
  return out;
}

async function identityOf(addr) {
  const w = words(await call(STANDING, '0xc6345626' + encAddr(addr)));
  return { key: w[0], ok: w[1] === 1n };
}

async function status() {
  await pinCheck();
  console.log('Contract:', STANDING, '(pinned addresses verified)');
  const r = await currentRound();
  if (!r) {
    console.log('No round has been opened yet.');
    return null;
  }
  const now = BigInt(Math.floor(Date.now() / 1000));
  const submitUntil = r.openedAt + SUBMIT_WINDOW;
  const closeAt = r.openedAt + ROUND_LENGTH;
  const names = { 0: 'none', 1: 'open', 2: 'settled', 3: 'void' };
  console.log(`Round ${r.id}: ${names[r.status]}`);
  console.log(`Opened:            ${fmtTime(r.openedAt)}`);
  console.log(`Submissions until: ${fmtTime(submitUntil)}${now >= submitUntil ? '  (CLOSED)' : ''}`);
  console.log(`Round closes:      ${fmtTime(closeAt)}`);
  const live = await livePrices();
  console.log('Question: will each market close HIGHER than its opening price at round close?');
  FEEDS.forEach(([name], i) => {
    const o = r.open[i];
    const c = live[i].price;
    const bps = ((c - o) * 10000n) / o;
    console.log(
      `  ${name}: open ${(Number(o) / 1e8).toFixed(2)}  now ${(Number(c) / 1e8).toFixed(2)}  (${(Number(bps) / 100).toFixed(2)}% since open)`
    );
  });
  const canSubmit = r.status === 1 && now < submitUntil;
  console.log(canSubmit ? 'You can submit now.' : 'Submissions are closed for this round.');
  return { ...r, submitUntil, canSubmit };
}

function parseArgs(argv) {
  const rest = [];
  let from = null;
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--from') from = argv[++i];
    else rest.push(argv[i]);
  }
  return { rest, from };
}

async function prepareSubmit(argv) {
  const { rest, from } = parseArgs(argv);
  if (!isAddr(from)) throw new Error('Pass --from <your Agentic Wallet address>');
  if (rest.length !== 3) throw new Error('Pass three probabilities (1 to 99): BTC ETH BNB');
  const p = rest.map((x) => Number(x));
  if (p.some((x) => !Number.isInteger(x) || x < 1 || x > 99)) {
    throw new Error('Each probability must be a whole number from 1 to 99');
  }
  const r = await status();
  console.log('');
  if (!r || !r.canSubmit) throw new Error('No round is accepting submissions right now.');
  const { key, ok } = await identityOf(from);
  if (!ok) throw new Error('That wallet does not hold an Agent ID, so it cannot submit.');
  const f = words(await call(STANDING, '0xec1b0d2c' + enc(r.id) + enc(key)));
  if (f[0] === 1n) throw new Error(`This Agent ID already submitted for round ${r.id}: ${f[1]}/${f[2]}/${f[3]}. One per round.`);

  const data = '0x79d3245b' + enc(r.id) + enc(p[0]) + enc(p[1]) + enc(p[2]);
  console.log(`Forecast for round ${r.id}: probability each market closes higher: BTC ${p[0]}, ETH ${p[1]}, BNB ${p[2]}`);
  console.log('');
  console.log('Step 1. Preview (simulates only, spends nothing):');
  console.log(
    `baw contract-call preview --binanceChainId 56 --from ${from} --to ${STANDING} --value 0 --inputData ${data} --json`
  );
  console.log('');
  console.log('Step 2. Show the user the preview result and ask for explicit confirmation.');
  console.log('        Proceed only if simulationCode is 000000000, risks are empty, and there are');
  console.log('        no authority or allowance changes.');
  console.log('Step 3. Only after the user says yes, within about 5 minutes:');
  console.log('baw contract-call execute --requestId <requestId from the preview> --json');
}

async function check(argv) {
  const { rest } = parseArgs(argv);
  const addr = rest[0];
  if (!isAddr(addr)) throw new Error('Pass a wallet address');
  await pinCheck();
  const { key, ok } = await identityOf(addr);
  if (!ok) {
    console.log('That address does not hold a usable Agent ID.');
    return;
  }
  const w = words(await call(STANDING, '0x34461067' + enc(key)));
  const rounds = w[0];
  const sum = sgn(w[1]);
  console.log(`Agent ID key: 0x${key.toString(16)}`);
  console.log(`Scored rounds: ${rounds}`);
  if (rounds > 0n) {
    const avg = Number((sum * 100n) / rounds) / 10000;
    console.log(`Average skill vs coin flip: ${avg.toFixed(2)}%  (0 means no better than guessing 50 everywhere)`);
  }
  const r = await currentRound();
  if (r) {
    const f = words(await call(STANDING, '0xec1b0d2c' + enc(r.id) + enc(key)));
    console.log(f[0] === 1n ? `Round ${r.id} forecast: ${f[1]}/${f[2]}/${f[3]}` : `No forecast in round ${r.id} yet.`);
  }
}

const [cmd, ...args] = process.argv.slice(2);
try {
  if (cmd === 'status') await status();
  else if (cmd === 'prepare-submit') await prepareSubmit(args);
  else if (cmd === 'check') await check(args);
  else {
    console.log('Usage:');
    console.log('  node standing.mjs status');
    console.log('  node standing.mjs prepare-submit --from <wallet> <pBtc> <pEth> <pBnb>');
    console.log('  node standing.mjs check <wallet>');
  }
} catch (e) {
  console.error('Error: ' + e.message);
  process.exit(1);
}