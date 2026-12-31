// Azure Diagram Analyzer - Frontend JavaScript

let selectedFile = null;
let currentJobId = null;
let statusCheckInterval = null;

// DOM Elements
const dropZone = document.getElementById('drop-zone');
const fileInput = document.getElementById('file-input');
const filePreview = document.getElementById('file-preview');
const previewImage = document.getElementById('preview-image');
const fileName = document.getElementById('file-name');
const fileSize = document.getElementById('file-size');
const removeFileBtn = document.getElementById('remove-file');
const submitButton = document.getElementById('submit-button');

const uploadSection = document.getElementById('upload-section');
const progressSection = document.getElementById('progress-section');
const resultsSection = document.getElementById('results-section');
const errorSection = document.getElementById('error-section');

const progressFill = document.getElementById('progress-fill');
const progressText = document.getElementById('progress-text');
const progressPercentage = document.getElementById('progress-percentage');

const resultCaption = document.getElementById('result-caption');
const serviceCount = document.getElementById('service-count');
const connectionCount = document.getElementById('connection-count');
const confidenceScore = document.getElementById('confidence-score');
const servicesContainer = document.getElementById('services-container');
const jsonOutput = document.getElementById('json-output');

const downloadButton = document.getElementById('download-button');
const analyzeAnotherBtn = document.getElementById('analyze-another');
const retryButton = document.getElementById('retry-button');
const errorMessage = document.getElementById('error-message');

// Initialize event listeners
function init() {
    // Drag and drop events
    dropZone.addEventListener('click', () => fileInput.click());
    dropZone.addEventListener('dragover', handleDragOver);
    dropZone.addEventListener('dragleave', handleDragLeave);
    dropZone.addEventListener('drop', handleDrop);

    // File input
    fileInput.addEventListener('change', handleFileSelect);

    // Buttons
    removeFileBtn.addEventListener('click', removeFile);
    submitButton.addEventListener('click', uploadAndAnalyze);
    downloadButton.addEventListener('click', downloadJson);
    analyzeAnotherBtn.addEventListener('click', reset);
    retryButton.addEventListener('click', reset);

    // Prevent default drag behavior
    ['dragenter', 'dragover', 'dragleave', 'drop'].forEach(eventName => {
        dropZone.addEventListener(eventName, preventDefaults);
        document.body.addEventListener(eventName, preventDefaults);
    });
}

function preventDefaults(e) {
    e.preventDefault();
    e.stopPropagation();
}

function handleDragOver(e) {
    dropZone.classList.add('drag-over');
}

function handleDragLeave(e) {
    dropZone.classList.remove('drag-over');
}

function handleDrop(e) {
    dropZone.classList.remove('drag-over');
    const files = e.dataTransfer.files;
    if (files.length > 0) {
        handleFile(files[0]);
    }
}

function handleFileSelect(e) {
    const files = e.target.files;
    if (files.length > 0) {
        handleFile(files[0]);
    }
}

function handleFile(file) {
    // Validate file type
    const validTypes = ['image/png', 'image/jpeg', 'image/jpg', 'image/gif', 'image/bmp', 'image/svg+xml', 'image/webp'];
    if (!validTypes.includes(file.type)) {
        showError('Invalid file type. Please upload an image file (PNG, JPG, GIF, BMP, SVG, WebP).');
        return;
    }

    // Validate file size (16MB)
    const maxSize = 16 * 1024 * 1024;
    if (file.size > maxSize) {
        showError('File is too large. Maximum size is 16MB.');
        return;
    }

    selectedFile = file;
    displayFilePreview(file);
    submitButton.disabled = false;
}

function displayFilePreview(file) {
    // Read and display image
    const reader = new FileReader();
    reader.onload = (e) => {
        previewImage.src = e.target.result;
    };
    reader.readAsDataURL(file);

    // Display file details
    fileName.textContent = file.name;
    fileSize.textContent = formatFileSize(file.size);

    // Show preview, hide drop zone content
    document.querySelector('.drop-zone-content').style.display = 'none';
    filePreview.style.display = 'flex';
}

function formatFileSize(bytes) {
    if (bytes === 0) return '0 Bytes';
    const k = 1024;
    const sizes = ['Bytes', 'KB', 'MB', 'GB'];
    const i = Math.floor(Math.log(bytes) / Math.log(k));
    return Math.round(bytes / Math.pow(k, i) * 100) / 100 + ' ' + sizes[i];
}

function removeFile() {
    selectedFile = null;
    fileInput.value = '';
    document.querySelector('.drop-zone-content').style.display = 'flex';
    filePreview.style.display = 'none';
    submitButton.disabled = true;
}

async function uploadAndAnalyze() {
    if (!selectedFile) return;

    // Disable submit button
    submitButton.disabled = true;
    submitButton.innerHTML = '<span class="button-text">Uploading...</span>';

    // Show progress section
    uploadSection.style.display = 'none';
    progressSection.style.display = 'block';

    try {
        // Upload file
        const formData = new FormData();
        formData.append('file', selectedFile);

        const response = await fetch('/upload', {
            method: 'POST',
            body: formData
        });

        if (!response.ok) {
            const error = await response.json();
            throw new Error(error.error || 'Upload failed');
        }

        const data = await response.json();
        currentJobId = data.job_id;

        // Start checking status
        startStatusCheck();

    } catch (error) {
        console.error('Upload error:', error);
        showError(error.message || 'Failed to upload file. Please try again.');
    }
}

function startStatusCheck() {
    statusCheckInterval = setInterval(checkStatus, 1000); // Check every second
}

async function checkStatus() {
    if (!currentJobId) return;

    try {
        const response = await fetch(`/status/${currentJobId}`);
        
        if (!response.ok) {
            throw new Error('Failed to check status');
        }

        const data = await response.json();
        updateProgress(data);

        if (data.status === 'completed') {
            clearInterval(statusCheckInterval);
            await loadResults();
        } else if (data.status === 'error') {
            clearInterval(statusCheckInterval);
            showError(data.error || 'Analysis failed');
        }

    } catch (error) {
        console.error('Status check error:', error);
        clearInterval(statusCheckInterval);
        showError('Failed to check analysis status. Please refresh the page.');
    }
}

function updateProgress(data) {
    const progress = data.progress || 0;
    progressFill.style.width = `${progress}%`;
    progressPercentage.textContent = `${progress}%`;

    // Update status text
    const statusMessages = {
        'uploading': 'Uploading diagram to Azure Storage...',
        'analyzing': 'Analyzing diagram with Computer Vision...',
        'generating_json': 'Generating Microsoft Agent JSON...',
        'completed': 'Analysis completed!',
        'error': 'An error occurred'
    };
    progressText.textContent = statusMessages[data.status] || 'Processing...';

    // Update step indicators
    updateStepIndicators(data.status);
}

function updateStepIndicators(currentStatus) {
    const steps = ['uploading', 'analyzing', 'generating_json', 'completed'];
    const currentIndex = steps.indexOf(currentStatus);

    document.querySelectorAll('.status-step').forEach((step, index) => {
        step.classList.remove('active', 'completed');
        
        if (index < currentIndex) {
            step.classList.add('completed');
        } else if (index === currentIndex) {
            step.classList.add('active');
        }
    });
}

async function loadResults() {
    try {
        const response = await fetch(`/result/${currentJobId}`);
        
        if (!response.ok) {
            throw new Error('Failed to load results');
        }

        const data = await response.json();
        displayResults(data);

    } catch (error) {
        console.error('Load results error:', error);
        showError('Failed to load analysis results. Please try again.');
    }
}

function displayResults(data) {
    // Hide progress, show results
    progressSection.style.display = 'none';
    resultsSection.style.display = 'block';

    // Display caption
    resultCaption.textContent = data.diagram_info?.caption || 'Architecture Diagram Analysis';

    // Display stats
    serviceCount.textContent = data.azure_architecture?.service_count || 0;
    connectionCount.textContent = data.azure_architecture?.connection_count || 0;
    const confidence = data.metadata?.confidence_score || 0;
    confidenceScore.textContent = `${Math.round(confidence * 100)}%`;

    // Display services
    servicesContainer.innerHTML = '';
    const services = data.azure_architecture?.services || [];
    services.forEach(service => {
        const serviceItem = document.createElement('div');
        serviceItem.className = 'service-item';
        serviceItem.innerHTML = `
            <div class="service-name">${service.name}</div>
            <div class="service-type">Type: ${service.type}</div>
            <div class="service-confidence">Confidence: ${Math.round(service.confidence * 100)}%</div>
        `;
        servicesContainer.appendChild(serviceItem);
    });

    // Display JSON
    jsonOutput.textContent = JSON.stringify(data, null, 2);

    // Store data for download
    window.analysisResult = data;
}

function downloadJson() {
    if (!window.analysisResult) return;

    const dataStr = JSON.stringify(window.analysisResult, null, 2);
    const dataBlob = new Blob([dataStr], { type: 'application/json' });
    const url = URL.createObjectURL(dataBlob);
    
    const link = document.createElement('a');
    link.href = url;
    link.download = `azure-diagram-analysis-${currentJobId}.json`;
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    URL.revokeObjectURL(url);
}

function showError(message) {
    errorMessage.textContent = message;
    uploadSection.style.display = 'none';
    progressSection.style.display = 'none';
    resultsSection.style.display = 'none';
    errorSection.style.display = 'block';
}

function reset() {
    // Clear state
    selectedFile = null;
    currentJobId = null;
    window.analysisResult = null;
    
    if (statusCheckInterval) {
        clearInterval(statusCheckInterval);
        statusCheckInterval = null;
    }

    // Reset UI
    fileInput.value = '';
    removeFile();
    submitButton.disabled = true;
    submitButton.innerHTML = '<span class="button-text">Analyze Diagram</span>';

    // Reset progress
    progressFill.style.width = '0%';
    progressPercentage.textContent = '0%';
    progressText.textContent = 'Initializing...';
    
    document.querySelectorAll('.status-step').forEach(step => {
        step.classList.remove('active', 'completed');
    });

    // Show upload section
    uploadSection.style.display = 'block';
    progressSection.style.display = 'none';
    resultsSection.style.display = 'none';
    errorSection.style.display = 'none';
}

// Initialize on page load
document.addEventListener('DOMContentLoaded', init);
