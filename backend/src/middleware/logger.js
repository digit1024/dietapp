import morgan from 'morgan';
import { NODE_ENV } from '../config/constants.js';

/**
 * Request logger middleware
 */
export const requestLogger = morgan(NODE_ENV === 'production' ? 'combined' : 'dev');
