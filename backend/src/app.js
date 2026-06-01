import express from 'express';
import cors from 'cors';
import helmet from 'helmet';
import swaggerUi from 'swagger-ui-express';
import path from 'path';
import { fileURLToPath } from 'url';
import { API_PREFIX, NODE_ENV } from './config/constants.js';
import mealRoutes from './routes/mealRoutes.js';
import foodRoutes from './routes/foodRoutes.js';
import authRoutes from './routes/authRoutes.js';
import { errorHandler, notFound } from './middleware/errorHandler.js';
import { requestLogger } from './middleware/logger.js';
import { apiKeyAuth } from './middleware/apiKeyAuth.js';
import swaggerSpec from './config/swagger.js';
import rateLimit from 'express-rate-limit';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

const app = express();

// Security middleware
app.use(helmet());
app.use(cors());

// Body parsing middleware
app.use(express.json());
app.use(express.urlencoded({ extended: true }));

// Request logging
app.use(requestLogger);

/**
 * @swagger
 * /health:
 *   get:
 *     summary: API health check
 *     description: |
 *       Check the operational status of the API server. 
 *       Returns a success response with current timestamp if the server is running properly.
 *       Useful for monitoring, load balancers, and service health checks.
 *     tags: [Health]
 *     responses:
 *       200:
 *         description: API is running
 *         content:
 *           application/json:
 *             schema:
 *               type: object
 *               properties:
 *                 success:
 *                   type: boolean
 *                   example: true
 *                 message:
 *                   type: string
 *                   example: 'Diet Tracker API is running'
 *                 timestamp:
 *                   type: string
 *                   format: date-time
 *                   example: '2024-01-15T08:30:00.000Z'
 */
app.get('/health', (req, res) => {
  res.json({
    success: true,
    message: 'Diet Tracker API is running',
    timestamp: new Date().toISOString()
  });
});

// Swagger UI
app.use('/api-docs', swaggerUi.serve, swaggerUi.setup(swaggerSpec, {
  customCss: '.swagger-ui .topbar { display: none }',
  customSiteTitle: 'Diet Tracker API Documentation'
}));

// Swagger JSON endpoint
app.get('/api-docs.json', (req, res) => {
  res.setHeader('Content-Type', 'application/json');
  res.send(swaggerSpec);
});

// Public auth routes (pairing)
app.use(`${API_PREFIX}/auth`, authRoutes);

const apiLimiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: process.env.NODE_ENV === 'test' ? 10000 : 300,
  standardHeaders: true,
  legacyHeaders: false,
  handler: (req, res) => {
    res.status(429).json({
      success: false,
      error: 'Too many requests',
      code: 'RATE_LIMITED',
    });
  },
});

// Protected API routes
app.use(`${API_PREFIX}`, apiLimiter);
app.use(`${API_PREFIX}/meals`, apiKeyAuth, mealRoutes);
app.use(`${API_PREFIX}/foods`, apiKeyAuth, foodRoutes);

// Serve static files from frontend build in production
if (NODE_ENV === 'production') {
  const frontendBuildPath = path.join(__dirname, '../../frontend/dist');
  app.use(express.static(frontendBuildPath));
  
  // Serve index.html for all non-API routes (SPA routing)
  // This must be after all API routes but before the notFound middleware
  app.get('*', (req, res, next) => {
    // Skip SPA routing for API and docs routes (they should be handled above)
    if (req.path.startsWith('/api') || req.path.startsWith('/api-docs') || req.path.startsWith('/health')) {
      return next(); // Pass to notFound middleware
    }
    res.sendFile(path.join(frontendBuildPath, 'index.html'));
  });
}

// Error handling
app.use(notFound);
app.use(errorHandler);

export default app;
