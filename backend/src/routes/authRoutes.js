import express from 'express';
import { pairDevice } from '../controllers/authController.js';

const router = express.Router();

router.post('/pair', pairDevice);

export default router;
