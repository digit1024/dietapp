import express from 'express';
import cors from 'cors';
import helmet from 'helmet';
import { API_PREFIX } from './config/constants.js';
import mealRoutes from './routes/mealRoutes.js';
import { errorHandler, notFound } from './middleware/errorHandler.js';
import { requestLogger } from './middleware/logger.js';

const app = express();

// Security middleware
app.use(helmet());
app.use(cors());

// Body parsing middleware
app.use(express.json());
app.use(express.urlencoded({ extended: true }));

// Request logging
app.use(requestLogger);

// Health check
app.get('/health', (req, res) => {
  res.json({
    success: true,
    message: 'Diet Tracker API is running',
    timestamp: new Date().toISOString()
  });
});

// API routes
app.use(`${API_PREFIX}/meals`, mealRoutes);

// Error handling
app.use(notFound);
app.use(errorHandler);

export default app;
