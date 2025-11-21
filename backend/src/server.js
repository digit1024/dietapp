import app from './app.js';
import { PORT, NODE_ENV } from './config/constants.js';
import sequelize from './config/database.js';

const startServer = async () => {
  try {
    // Test database connection
    await sequelize.authenticate();
    console.log('✅ Database connection established successfully');

    // Sync models (optional - for development)
    if (NODE_ENV === 'development') {
      await sequelize.sync();
      console.log('✅ Database models synchronized');
    }

    const server = app.listen(PORT, () => {
      console.log(`
╔═══════════════════════════════════════════╗
║   🥗 Diet Tracker API Server             ║
╠═══════════════════════════════════════════╣
║   Environment: ${NODE_ENV.padEnd(28)}║
║   Port:        ${PORT.toString().padEnd(28)}║
║   URL:         http://localhost:${PORT.toString().padEnd(18)}║
║   API:         http://localhost:${PORT}/api/v1    ║
║   Database:    Connected                  ║
╚═══════════════════════════════════════════╝
      `);
    });

    return server;
  } catch (error) {
    console.error('❌ Unable to connect to the database:', error);
    process.exit(1);
  }
};

const server = await startServer();

// Graceful shutdown
process.on('SIGTERM', () => {
  console.log('SIGTERM received, shutting down gracefully...');
  server.close(() => {
    console.log('Server closed');
    process.exit(0);
  });
});

export default server;
