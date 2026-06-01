#!/usr/bin/env node
import 'dotenv/config';
import sequelize from '../src/config/database.js';
import '../src/models/PairingCode.js';
import ApiKeyService from '../src/services/ApiKeyService.js';

async function main() {
  await sequelize.authenticate();
  await sequelize.sync();
  const { code, expiresAt } = await ApiKeyService.createPairingCode(5);
  console.log('\nPairing code (valid 5 minutes):\n');
  console.log(code);
  console.log(`\nExpires: ${expiresAt.toISOString()}\n`);
  await sequelize.close();
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
