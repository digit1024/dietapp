# 🚀 Quick Start Guide

Get the Diet Tracker app running in **2 minutes**!

## Prerequisites

- Node.js 18+ installed
- Two terminal windows

## Installation & Run

### Step 1: Install Backend Dependencies

```bash
cd backend
npm install
```

### Step 2: Install Frontend Dependencies

```bash
cd ../frontend
npm install
```

### Step 3: Start Backend (Terminal 1)

```bash
cd backend
npm run dev
```

You should see:
```
╔═══════════════════════════════════════════╗
║   🥗 Diet Tracker API Server             ║
╠═══════════════════════════════════════════╣
║   Environment: development                ║
║   Port:        5000                       ║
║   URL:         http://localhost:5000      ║
║   API:         http://localhost:5000/api/v1 ║
╚═══════════════════════════════════════════╝
```

### Step 4: Start Frontend (Terminal 2)

```bash
cd frontend
npm run dev
```

You should see:
```
  VITE v5.x.x  ready in xxx ms

  ➜  Local:   http://localhost:3000/
  ➜  Network: use --host to expose
```

### Step 5: Open Browser

Visit: **http://localhost:3000**

## ✅ Verify Installation

### Test Backend

```bash
cd backend
npm test
```

Expected: ✅ 29 tests passed

### Test Frontend

```bash
cd frontend
npm test
```

Expected: ✅ 25 tests passed

## 🎯 Quick Feature Tour

1. **View Today's Summary** - See calories and macros at the top
2. **Add a Meal** - Fill out the form and click "Add Meal"
3. **Navigate Dates** - Use ◀ ▶ buttons or date picker
4. **Edit Meal** - Click ✏️ Edit on any meal
5. **Delete Meal** - Click 🗑️ Delete (confirms first)

## 📊 Project Structure

```
dietapp/
├── backend/          # Express.js API (Port 5000)
│   ├── src/
│   │   ├── controllers/
│   │   ├── models/
│   │   ├── routes/
│   │   └── ...
│   └── tests/
│
└── frontend/         # React App (Port 3000)
    ├── src/
    │   ├── components/
    │   ├── hooks/
    │   └── services/
    └── __tests__/
```

## 🛠️ Development Commands

### Backend

```bash
npm run dev     # Development with auto-reload
npm start       # Production mode
npm test        # Run tests
npm run test:coverage  # Coverage report
```

### Frontend

```bash
npm run dev     # Development server
npm run build   # Build for production
npm test        # Run tests
npm run test:ui # Tests with UI
```

## 🐛 Troubleshooting

### Port Already in Use

**Backend (5000):**
```bash
# Linux/Mac
lsof -ti:5000 | xargs kill -9

# Or change port
PORT=5001 npm run dev
```

**Frontend (3000):**
```bash
# Vite will auto-select next available port
# Or edit vite.config.js to change port
```

### Module Not Found

```bash
# Clean install
rm -rf node_modules package-lock.json
npm install
```

### Tests Failing

```bash
# Clear cache and rerun
npm test -- --clearCache
npm test
```

## 📡 API Testing

Test the backend API directly:

```bash
# Health check
curl http://localhost:5000/health

# Get all meals
curl http://localhost:5000/api/v1/meals

# Create a meal
curl -X POST http://localhost:5000/api/v1/meals \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Test Meal",
    "calories": 300,
    "protein": 20,
    "carbs": 30,
    "fats": 10,
    "mealType": "lunch"
  }'

# Get daily summary
curl http://localhost:5000/api/v1/meals/summary/2024-01-15
```

## 🎨 Customization

### Change Theme Colors

Edit `frontend/src/App.css`:

```css
:root {
  --primary: #4CAF50;     /* Green */
  --secondary: #2196F3;   /* Blue */
  --danger: #f44336;      /* Red */
}
```

### Change Port

**Backend:**
```bash
# Create .env file in backend/
PORT=8080
```

**Frontend:**
Edit `vite.config.js`:
```javascript
server: {
  port: 3001
}
```

## 📚 Learn More

- [Full Documentation](README.md)
- [Backend Documentation](backend/README.md)
- [Frontend Documentation](frontend/README.md)

## 🆘 Need Help?

Check the main README.md for:
- Complete API documentation
- Architecture details
- Testing guidelines
- Deployment instructions

---

**Happy Coding! 🥗**
