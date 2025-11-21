import { HTTP_STATUS, NODE_ENV } from '../config/constants.js';

/**
 * Global error handler middleware
 */
export const errorHandler = (err, req, res, next) => {
  console.error('Error:', err);

  const error = {
    success: false,
    error: err.message || 'Internal Server Error'
  };

  // Include stack trace in development
  if (NODE_ENV === 'development') {
    error.stack = err.stack;
  }

  res.status(err.statusCode || HTTP_STATUS.INTERNAL_SERVER_ERROR).json(error);
};

/**
 * 404 Not Found handler
 */
export const notFound = (req, res, next) => {
  res.status(HTTP_STATUS.NOT_FOUND).json({
    success: false,
    error: `Route ${req.originalUrl} not found`
  });
};
