#!/usr/bin/env node
import 'dotenv/config';
import sequelize from '../src/config/database.js';
import '../src/models/ApiKey.js';
import ApiKeyService from '../src/services/ApiKeyService.js';

const label =
  process.argv.find((a) => a.startsWith('--label='))?.split('=')[1] ||
  process.argv[process.argv.indexOf('--label') + 1] ||
  'CLI device';

async function main() {
  await sequelize.authenticate();
  await sequelize.sync();
  const { apiKey, keyId, keyPrefix } = await ApiKeyService.issueKey(label);
  console.log('\nAPI key issued (store securely — shown once):\n');
  console.log(apiKey);
  console.log(`\nkeyId: ${keyId}`);
  console.log(`prefix: ${keyPrefix}\n`);
  await sequelize.close();
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
