import sequelize from '../../src/config/database.js';
import '../../src/models/Meal.js';
import '../../src/models/Food.js';
import '../../src/models/ApiKey.js';
import '../../src/models/PairingCode.js';

beforeAll(async () => {
  await sequelize.sync({ force: true });
});

afterAll(async () => {
  await sequelize.close();
});
