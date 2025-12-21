#!/bin/bash
cd "$(dirname "$0")"

# Kill any existing server on port 8000
if lsof -ti:8000 > /dev/null 2>&1; then
    echo "Останавливаю старый процесс на порту 8000..."
    lsof -ti:8000 | xargs kill 2>/dev/null
    sleep 1
fi

# Create venv if it doesn't exist
if [ ! -d "venv" ]; then
    python3 -m venv venv
fi

# Install dependencies
./venv/bin/pip install -q -r requirements.txt

# Install email-validator if not present
./venv/bin/pip install -q email-validator 2>/dev/null || true

# Run server
echo "Запускаю сервер на http://localhost:8000..."
./venv/bin/python main.py

