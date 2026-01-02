#!/bin/bash

# Setup script to enable/disable autostart for Diet Tracker App
# This uses systemd user services (D-Bus based)

set -e

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
SERVICE_NAME="dietapp.service"
SYSTEMD_USER_DIR="$HOME/.config/systemd/user"
SERVICE_FILE="$SYSTEMD_USER_DIR/$SERVICE_NAME"

# Colors
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

function enable_autostart() {
    echo -e "${BLUE}🔧 Setting up autostart for Diet Tracker App...${NC}"
    
    # Create systemd user directory if it doesn't exist
    mkdir -p "$SYSTEMD_USER_DIR"
    
    # Copy service file
    if [ -f "$SCRIPT_DIR/$SERVICE_NAME" ]; then
        # Replace %h with actual home directory in the service file
        sed "s|%h|$HOME|g" "$SCRIPT_DIR/$SERVICE_NAME" > "$SERVICE_FILE"
        echo -e "${GREEN}✅ Service file installed to $SERVICE_FILE${NC}"
    else
        echo -e "${RED}❌ Service file not found: $SCRIPT_DIR/$SERVICE_NAME${NC}"
        exit 1
    fi
    
    # Reload systemd user daemon
    systemctl --user daemon-reload
    echo -e "${GREEN}✅ Systemd user daemon reloaded${NC}"
    
    # Enable the service
    systemctl --user enable "$SERVICE_NAME"
    echo -e "${GREEN}✅ Service enabled for autostart${NC}"
    
    # Start the service now (optional)
    read -p "Start the service now? (y/n) " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        systemctl --user start "$SERVICE_NAME"
        echo -e "${GREEN}✅ Service started${NC}"
        echo -e "${BLUE}📊 Check status with: systemctl --user status $SERVICE_NAME${NC}"
        echo -e "${BLUE}📋 View logs with: journalctl --user -u $SERVICE_NAME -f${NC}"
    fi
    
    echo ""
    echo -e "${GREEN}✅ Autostart setup complete!${NC}"
    echo -e "${YELLOW}ℹ️  The service will start automatically on login${NC}"
    echo -e "${BLUE}🔒 HTTPS is enabled by default (if certificates exist)${NC}"
    echo -e "${BLUE}🌐 Server will listen on 0.0.0.0 (all network interfaces)${NC}"
}

function disable_autostart() {
    echo -e "${YELLOW}🛑 Disabling autostart for Diet Tracker App...${NC}"
    
    # Stop the service if running
    if systemctl --user is-active --quiet "$SERVICE_NAME"; then
        systemctl --user stop "$SERVICE_NAME"
        echo -e "${GREEN}✅ Service stopped${NC}"
    fi
    
    # Disable the service
    systemctl --user disable "$SERVICE_NAME" 2>/dev/null || true
    echo -e "${GREEN}✅ Service disabled${NC}"
    
    # Remove service file
    if [ -f "$SERVICE_FILE" ]; then
        rm "$SERVICE_FILE"
        echo -e "${GREEN}✅ Service file removed${NC}"
    fi
    
    # Reload systemd user daemon
    systemctl --user daemon-reload
    echo -e "${GREEN}✅ Systemd user daemon reloaded${NC}"
    
    echo ""
    echo -e "${GREEN}✅ Autostart disabled${NC}"
}

function show_status() {
    echo -e "${BLUE}📊 Diet Tracker App Service Status:${NC}"
    echo ""
    systemctl --user status "$SERVICE_NAME" --no-pager || echo -e "${RED}Service not found or not running${NC}"
}

function show_logs() {
    echo -e "${BLUE}📋 Showing logs (Ctrl+C to exit):${NC}"
    journalctl --user -u "$SERVICE_NAME" -f
}

# Main script logic
case "${1:-}" in
    enable)
        enable_autostart
        ;;
    disable)
        disable_autostart
        ;;
    status)
        show_status
        ;;
    logs)
        show_logs
        ;;
    *)
        echo "Usage: $0 {enable|disable|status|logs}"
        echo ""
        echo "Commands:"
        echo "  enable   - Enable autostart on login"
        echo "  disable  - Disable autostart"
        echo "  status   - Show service status"
        echo "  logs     - Show service logs (follow mode)"
        exit 1
        ;;
esac
