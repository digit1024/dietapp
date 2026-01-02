#!/bin/bash

# Generate self-signed SSL certificates for local development
# These certificates will work for localhost and can be used for HTTPS

set -e

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
CERTS_DIR="$SCRIPT_DIR/backend/certs"
CERT_FILE="$CERTS_DIR/cert.pem"
KEY_FILE="$CERTS_DIR/key.pem"

# Colors
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo -e "${BLUE}🔐 Generating self-signed SSL certificates...${NC}"
echo ""

# Check if OpenSSL is installed
if ! command -v openssl &> /dev/null; then
    echo -e "${RED}❌ OpenSSL is not installed.${NC}"
    echo -e "${YELLOW}   Please install OpenSSL:${NC}"
    echo -e "   sudo apt-get install openssl  # Ubuntu/Debian"
    echo -e "   sudo dnf install openssl      # Fedora"
    exit 1
fi

# Create certs directory if it doesn't exist
mkdir -p "$CERTS_DIR"

# Check if certificates already exist
if [ -f "$CERT_FILE" ] && [ -f "$KEY_FILE" ]; then
    echo -e "${YELLOW}⚠️  Certificates already exist!${NC}"
    read -p "Overwrite existing certificates? (y/n) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        echo -e "${BLUE}ℹ️  Keeping existing certificates${NC}"
        exit 0
    fi
    echo -e "${YELLOW}   Removing old certificates...${NC}"
    rm -f "$CERT_FILE" "$KEY_FILE"
fi

# Generate private key
echo -e "${BLUE}📝 Generating private key...${NC}"
openssl genrsa -out "$KEY_FILE" 2048

# Generate certificate signing request and self-signed certificate
echo -e "${BLUE}📝 Generating certificate...${NC}"
openssl req -new -x509 -key "$KEY_FILE" -out "$CERT_FILE" -days 365 -sha256 \
    -subj "/C=US/ST=State/L=City/O=DietApp/CN=localhost" \
    -addext "subjectAltName=DNS:localhost,DNS:*.localhost,IP:127.0.0.1,IP:0.0.0.0"

# Set appropriate permissions
chmod 600 "$KEY_FILE"
chmod 644 "$CERT_FILE"

echo ""
echo -e "${GREEN}✅ Certificates generated successfully!${NC}"
echo ""
echo -e "${BLUE}📋 Certificate Details:${NC}"
echo -e "   Certificate: ${CERT_FILE}"
echo -e "   Private Key: ${KEY_FILE}"
echo -e "   Valid for:   365 days"
echo ""
echo -e "${YELLOW}ℹ️  These are self-signed certificates for local development${NC}"
echo -e "${YELLOW}   Your browser will show a security warning - this is normal${NC}"
echo -e "${YELLOW}   Click 'Advanced' and 'Proceed to localhost' to continue${NC}"
echo ""
echo -e "${GREEN}🚀 You can now use HTTPS with your Diet Tracker App!${NC}"
