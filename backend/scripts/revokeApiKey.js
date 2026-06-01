#!/usr/bin/env node
import 'dotenv/config';
import sequelize from '../src/config/database.js';
import '../src/models/ApiKey.js';
import ApiKeyService from '../src/services/ApiKeyService.js';

const idArg =
  process.argv.find((a) => a.startsWith('--id='))?.split('=')[1] ||
  process.argv[process.argv.indexOf('--id') + 1];

async function main() {
  if (!idArg) {
    console.error('Usage: node scripts/revokeApiKey.js --id <keyId>');
    process.exit(1);
  }
  await sequelize.authenticate();
  await sequelize.sync();
  const result = await ApiKeyService.revokeKey(Number(idArg));
  if (!result) {
    console.error('Key not found');
    process.exit(1);
  }
  console.log(`Revoked API key id ${idArg}`);
  await sequelize.close();
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
