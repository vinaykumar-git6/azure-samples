#!/usr/bin/env python
"""
Run script for Azure Diagram Analyzer
"""
import os
import sys
from pathlib import Path

def check_environment():
    """Check if required environment variables are set."""
    required_vars = [
        'AZURE_STORAGE_CONNECTION_STRING',
        'AZURE_STORAGE_CONTAINER_NAME',
        'AZURE_COMPUTER_VISION_ENDPOINT',
        'AZURE_COMPUTER_VISION_KEY'
    ]
    
    missing = []
    for var in required_vars:
        if not os.getenv(var):
            missing.append(var)
    
    if missing:
        print("❌ Missing required environment variables:")
        for var in missing:
            print(f"   - {var}")
        print("\nPlease set these variables in your .env file or environment.")
        print("See .env.template for reference.")
        return False
    
    return True

def check_dependencies():
    """Check if required packages are installed."""
    try:
        import flask
        import azure.storage.blob
        import azure.ai.vision.imageanalysis
        return True
    except ImportError as e:
        print(f"❌ Missing required package: {e}")
        print("\nPlease install dependencies:")
        print("   pip install -r requirements.txt")
        return False

def main():
    """Main entry point."""
    print("🚀 Starting Azure Architecture Diagram Analyzer...")
    print()
    
    # Load .env file if it exists
    env_file = Path(__file__).parent / '.env'
    if env_file.exists():
        from dotenv import load_dotenv
        load_dotenv(env_file)
        print("✅ Loaded environment from .env file")
    else:
        print("⚠️  No .env file found - using system environment variables")
    
    print()
    
    # Check environment
    if not check_environment():
        sys.exit(1)
    
    # Check dependencies
    if not check_dependencies():
        sys.exit(1)
    
    print("✅ All checks passed")
    print()
    
    # Import and run app
    try:
        from app import app
        
        port = int(os.getenv('PORT', 5000))
        debug = os.getenv('FLASK_ENV') == 'development'
        
        print(f"🌐 Starting web server on http://localhost:{port}")
        print()
        print("Press CTRL+C to stop")
        print()
        
        app.run(
            host='0.0.0.0',
            port=port,
            debug=debug
        )
    
    except KeyboardInterrupt:
        print("\n\n👋 Shutting down...")
        sys.exit(0)
    
    except Exception as e:
        print(f"\n❌ Error starting application: {e}")
        sys.exit(1)

if __name__ == '__main__':
    main()
