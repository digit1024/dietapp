export default {
  testEnvironment: 'node',
  setupFiles: ['<rootDir>/tests/helpers/envSetup.js'],
  setupFilesAfterEnv: ['<rootDir>/tests/helpers/testSetup.js'],
  transform: {},
  moduleNameMapper: {
    '^(\\.{1,2}/.*)\\.js$': '$1',
  },
  testMatch: ['**/tests/**/*.test.js'],
  collectCoverageFrom: [
    'src/**/*.js',
    '!src/server.js',
  ],
  coverageDirectory: 'coverage',
  coverageThreshold: {
    global: {
      branches: 70,
      functions: 70,
      lines: 70,
      statements: 70
    }
  }
};
