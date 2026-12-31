"""
Azure Architecture Diagram Analyzer - Main Flask Application

This application provides a web interface for uploading Azure architecture diagrams,
storing them in Azure Blob Storage, and analyzing them using Azure Computer Vision
to extract Azure services and generate Microsoft Agent-compatible JSON output.
"""

import os
import uuid
import logging
from datetime import datetime
from flask import Flask, render_template, request, jsonify, send_file
from flask_cors import CORS
from dotenv import load_dotenv
from werkzeug.utils import secure_filename
import io

from services.storage_service import AzureStorageService
from services.vision_service import AzureVisionService
from services.json_generator import MicrosoftAgentJsonGenerator

# Load environment variables
load_dotenv()

# Configure logging
logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s - %(name)s - %(levelname)s - %(message)s'
)
logger = logging.getLogger(__name__)

# Initialize Flask application
app = Flask(__name__)
app.config['SECRET_KEY'] = os.getenv('FLASK_SECRET_KEY', 'dev-secret-key-change-me')
app.config['MAX_CONTENT_LENGTH'] = 16 * 1024 * 1024  # 16MB max file size
CORS(app)

# Allowed file extensions
ALLOWED_EXTENSIONS = {'png', 'jpg', 'jpeg', 'gif', 'bmp', 'svg', 'webp'}

# Initialize Azure services
try:
    storage_service = AzureStorageService(
        connection_string=os.getenv('AZURE_STORAGE_CONNECTION_STRING'),
        container_name=os.getenv('AZURE_STORAGE_CONTAINER_NAME', 'architecture-diagrams')
    )
    
    vision_service = AzureVisionService(
        endpoint=os.getenv('AZURE_COMPUTER_VISION_ENDPOINT'),
        key=os.getenv('AZURE_COMPUTER_VISION_KEY')
    )
    
    json_generator = MicrosoftAgentJsonGenerator()
    
    logger.info("Azure services initialized successfully")
except Exception as e:
    logger.error(f"Failed to initialize Azure services: {e}")
    raise

# In-memory storage for job status (use Redis/Database in production)
job_status = {}


def allowed_file(filename):
    """Check if file extension is allowed."""
    return '.' in filename and filename.rsplit('.', 1)[1].lower() in ALLOWED_EXTENSIONS


@app.route('/')
def index():
    """Render the main upload page."""
    return render_template('index.html')


@app.route('/upload', methods=['POST'])
def upload_diagram():
    """
    Handle diagram upload and trigger analysis.
    
    Returns:
        JSON response with job_id for tracking analysis progress
    """
    try:
        # Validate file upload
        if 'diagram' not in request.files:
            return jsonify({'error': 'No file uploaded'}), 400
        
        file = request.files['diagram']
        
        if file.filename == '':
            return jsonify({'error': 'No file selected'}), 400
        
        if not allowed_file(file.filename):
            return jsonify({'error': f'Invalid file type. Allowed: {", ".join(ALLOWED_EXTENSIONS)}'}), 400
        
        # Generate unique job ID
        job_id = str(uuid.uuid4())
        original_filename = secure_filename(file.filename)
        blob_name = f"{job_id}/{original_filename}"
        
        logger.info(f"Processing upload: {original_filename} with job_id: {job_id}")
        
        # Read file content
        file_content = file.read()
        file.seek(0)  # Reset file pointer
        
        # Update job status
        job_status[job_id] = {
            'status': 'uploading',
            'filename': original_filename,
            'timestamp': datetime.utcnow().isoformat(),
            'progress': 10
        }
        
        # Upload to Azure Blob Storage
        logger.info(f"Uploading to blob storage: {blob_name}")
        blob_url = storage_service.upload_blob(blob_name, file_content)
        
        job_status[job_id].update({
            'status': 'analyzing',
            'blob_url': blob_url,
            'progress': 30
        })
        
        # Analyze diagram with Computer Vision
        logger.info(f"Analyzing diagram with Computer Vision: {job_id}")
        vision_results = vision_service.analyze_diagram(file_content)
        
        job_status[job_id].update({
            'status': 'generating_json',
            'progress': 70
        })
        
        # Generate Microsoft Agent JSON
        logger.info(f"Generating Microsoft Agent JSON: {job_id}")
        agent_json = json_generator.generate(
            job_id=job_id,
            filename=original_filename,
            blob_url=blob_url,
            vision_results=vision_results
        )
        
        # Store JSON result in blob storage
        json_blob_name = f"{job_id}/analysis_result.json"
        json_url = storage_service.upload_json(json_blob_name, agent_json)
        
        job_status[job_id].update({
            'status': 'completed',
            'progress': 100,
            'result': agent_json,
            'json_url': json_url,
            'completed_at': datetime.utcnow().isoformat()
        })
        
        logger.info(f"Analysis completed successfully: {job_id}")
        
        return jsonify({
            'success': True,
            'job_id': job_id,
            'message': 'Diagram uploaded and analyzed successfully',
            'result_url': f'/result/{job_id}'
        }), 201
    
    except Exception as e:
        logger.error(f"Upload failed: {e}", exc_info=True)
        
        if job_id:
            job_status[job_id] = {
                'status': 'failed',
                'error': str(e),
                'timestamp': datetime.utcnow().isoformat()
            }
        
        return jsonify({
            'error': 'Failed to process diagram',
            'details': str(e)
        }), 500


@app.route('/status/<job_id>', methods=['GET'])
def get_status(job_id):
    """
    Get analysis job status.
    
    Args:
        job_id: Unique job identifier
    
    Returns:
        JSON response with current job status
    """
    if job_id not in job_status:
        return jsonify({'error': 'Job not found'}), 404
    
    status = job_status[job_id].copy()
    
    # Remove full result from status response (too large)
    if 'result' in status:
        status['has_result'] = True
        del status['result']
    
    return jsonify(status), 200


@app.route('/result/<job_id>', methods=['GET'])
def get_result(job_id):
    """
    Get analysis result as JSON.
    
    Args:
        job_id: Unique job identifier
    
    Returns:
        JSON response with analysis result
    """
    if job_id not in job_status:
        return jsonify({'error': 'Job not found'}), 404
    
    job = job_status[job_id]
    
    if job['status'] != 'completed':
        return jsonify({
            'error': 'Analysis not completed',
            'status': job['status']
        }), 400
    
    return jsonify(job['result']), 200


@app.route('/download/<job_id>', methods=['GET'])
def download_result(job_id):
    """
    Download analysis result as JSON file.
    
    Args:
        job_id: Unique job identifier
    
    Returns:
        JSON file download
    """
    if job_id not in job_status:
        return jsonify({'error': 'Job not found'}), 404
    
    job = job_status[job_id]
    
    if job['status'] != 'completed':
        return jsonify({
            'error': 'Analysis not completed',
            'status': job['status']
        }), 400
    
    # Create file-like object from JSON
    import json
    json_bytes = json.dumps(job['result'], indent=2).encode('utf-8')
    json_io = io.BytesIO(json_bytes)
    
    return send_file(
        json_io,
        mimetype='application/json',
        as_attachment=True,
        download_name=f'diagram_analysis_{job_id}.json'
    )


@app.route('/health', methods=['GET'])
def health_check():
    """Health check endpoint."""
    try:
        # Test Azure services connectivity
        storage_healthy = storage_service.check_health()
        vision_healthy = vision_service.check_health()
        
        return jsonify({
            'status': 'healthy' if (storage_healthy and vision_healthy) else 'degraded',
            'services': {
                'storage': 'connected' if storage_healthy else 'disconnected',
                'vision': 'connected' if vision_healthy else 'disconnected'
            },
            'timestamp': datetime.utcnow().isoformat()
        }), 200
    
    except Exception as e:
        logger.error(f"Health check failed: {e}")
        return jsonify({
            'status': 'unhealthy',
            'error': str(e),
            'timestamp': datetime.utcnow().isoformat()
        }), 503


@app.errorhandler(404)
def not_found(error):
    """Handle 404 errors."""
    return jsonify({'error': 'Endpoint not found'}), 404


@app.errorhandler(413)
def request_entity_too_large(error):
    """Handle file too large errors."""
    return jsonify({'error': 'File too large. Maximum size is 16MB'}), 413


@app.errorhandler(500)
def internal_error(error):
    """Handle 500 errors."""
    logger.error(f"Internal server error: {error}")
    return jsonify({'error': 'Internal server error'}), 500


if __name__ == '__main__':
    # Validate required environment variables
    required_env = [
        'AZURE_STORAGE_CONNECTION_STRING',
        'AZURE_COMPUTER_VISION_ENDPOINT',
        'AZURE_COMPUTER_VISION_KEY'
    ]
    
    missing_env = [var for var in required_env if not os.getenv(var)]
    if missing_env:
        logger.error(f"Missing required environment variables: {', '.join(missing_env)}")
        exit(1)
    
    # Start Flask application
    port = int(os.getenv('PORT', 5000))
    logger.info(f"Starting Azure Diagram Analyzer on port {port}")
    
    if os.getenv('FLASK_ENV') == 'production':
        from waitress import serve
        serve(app, host='0.0.0.0', port=port)
    else:
        app.run(host='0.0.0.0', port=port, debug=True)
