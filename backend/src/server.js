import app from './app.js';
import { PORT, NODE_ENV } from './config/constants.js';
import sequelize from './config/database.js';
import './models/Meal.js';
import './models/Food.js';
import './models/ApiKey.js';
import './models/PairingCode.js';
import https from 'https';
import http from 'http';
import fs from 'fs';
import path from 'path';
import { fileURLToPath } from 'url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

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

    // Listen on all interfaces (0.0.0.0) to allow network access
    const HOST = process.env.HOST || '0.0.0.0';
    const HTTPS_ENABLED = process.env.HTTPS_ENABLED === 'true' || process.env.HTTPS_ENABLED === '1';
    
    let server;
    let protocol = 'http';
    
    if (HTTPS_ENABLED) {
      // HTTPS configuration
      const certPath = path.join(__dirname, '../certs/cert.pem');
      const keyPath = path.join(__dirname, '../certs/key.pem');
      
      // Check if certificates exist
      if (!fs.existsSync(certPath) || !fs.existsSync(keyPath)) {
        console.error('❌ HTTPS enabled but certificates not found!');
        console.error(`   Certificate: ${certPath}`);
        console.error(`   Key: ${keyPath}`);
        console.error('   Falling back to HTTP...');
        protocol = 'http';
      } else {
        const httpsOptions = {
          cert: fs.readFileSync(certPath),
          key: fs.readFileSync(keyPath)
        };
        
        server = https.createServer(httpsOptions, app);
        protocol = 'https';
        console.log('🔒 HTTPS enabled with SSL certificates');
      }
    }
    
    // If HTTPS not enabled or certificates not found, use HTTP
    if (!server) {
      server = http.createServer(app);
    }
    
    server.listen(PORT, HOST, () => {
      const localUrl = `${protocol}://localhost:${PORT}`;
      const networkUrl = `${protocol}://${HOST === '0.0.0.0' ? '0.0.0.0' : HOST}:${PORT}`;
      const protocolDisplay = protocol.toUpperCase().padEnd(28);
      
      console.log(`
╔═══════════════════════════════════════════╗
║   🥗 Diet Tracker API Server             ║
╠═══════════════════════════════════════════╣
║   Environment: ${NODE_ENV.padEnd(28)}║
║   Protocol:    ${protocolDisplay}║
║   Port:        ${PORT.toString().padEnd(28)}║
║   Host:        ${HOST.padEnd(28)}║
║   Local URL:   ${localUrl.padEnd(28)}║
║   Network URL: ${networkUrl.padEnd(28)}║
║   API:         ${localUrl}/api/v1${' '.repeat(12)}║
║   Swagger:     ${localUrl}/api-docs${' '.repeat(11)}║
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
