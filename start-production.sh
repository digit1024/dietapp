#!/bin/bash

# Production start script for Diet Tracker App
# This script builds the frontend and starts the backend server
# Both will be accessible from the network (not just localhost)

set -e  # Exit on error

echo "🚀 Starting Diet Tracker App in Production Mode..."
echo ""

# Get the directory where the script is located
SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$SCRIPT_DIR"

# Colors for output
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Check if Node.js is installed
if ! command -v node &> /dev/null; then
    echo "❌ Node.js is not installed. Please install Node.js first."
    exit 1
fi

# Check if npm is installed
if ! command -v npm &> /dev/null; then
    echo "❌ npm is not installed. Please install npm first."
    exit 1
fi

echo -e "${BLUE}📦 Step 1: Building frontend for production...${NC}"
cd frontend

# Check if node_modules exists, if not, install dependencies
if [ ! -d "node_modules" ]; then
    echo -e "${YELLOW}⚠️  Frontend dependencies not found. Installing...${NC}"
    npm install
fi

# Build the frontend
npm run build

if [ $? -ne 0 ]; then
    echo "❌ Frontend build failed!"
    exit 1
fi

echo -e "${GREEN}✅ Frontend built successfully!${NC}"
echo ""

cd "$SCRIPT_DIR"

echo -e "${BLUE}🔧 Step 2: Checking backend dependencies...${NC}"
cd backend

# Check if node_modules exists, if not, install dependencies
if [ ! -d "node_modules" ]; then
    echo -e "${YELLOW}⚠️  Backend dependencies not found. Installing...${NC}"
    npm install
fi

cd "$SCRIPT_DIR"

echo -e "${BLUE}🌐 Step 3: Starting backend server...${NC}"

# Check for HTTPS support
CERT_PATH="$SCRIPT_DIR/backend/certs/cert.pem"
KEY_PATH="$SCRIPT_DIR/backend/certs/key.pem"

if [ -f "$CERT_PATH" ] && [ -f "$KEY_PATH" ]; then
    # Certificates exist, enable HTTPS by default (can be overridden with HTTPS_ENABLED=false)
    if [ "${HTTPS_ENABLED:-true}" != "false" ]; then
        export HTTPS_ENABLED=true
        echo -e "${GREEN}🔒 HTTPS enabled (certificates found)${NC}"
    else
        export HTTPS_ENABLED=false
        echo -e "${YELLOW}⚠️  HTTPS disabled (HTTPS_ENABLED=false)${NC}"
    fi
else
    # No certificates, use HTTP
    export HTTPS_ENABLED=false
    echo -e "${YELLOW}⚠️  HTTPS disabled (certificates not found)${NC}"
    echo -e "${YELLOW}   Certificate: $CERT_PATH${NC}"
    echo -e "${YELLOW}   Key: $KEY_PATH${NC}"
fi

# Set host to 0.0.0.0 to allow network access
export HOST="${HOST:-0.0.0.0}"
echo -e "${YELLOW}   Server will be accessible from the network (${HOST})${NC}"
echo -e "${YELLOW}   Frontend will be served from the backend${NC}"
echo ""

# Set production environment
export NODE_ENV=production

# Start the backend server
# The backend will serve the frontend static files
cd backend
node src/server.js

