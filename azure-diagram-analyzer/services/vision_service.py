"""
Azure Computer Vision Service

Handles analysis of architecture diagrams using Azure AI Vision.
"""

import logging
from azure.ai.vision.imageanalysis import ImageAnalysisClient
from azure.ai.vision.imageanalysis.models import VisualFeatures
from azure.core.credentials import AzureKeyCredential
from azure.core.exceptions import AzureError

logger = logging.getLogger(__name__)


class AzureVisionService:
    """Service for analyzing diagrams with Azure Computer Vision."""
    
    def __init__(self, endpoint, key):
        """
        Initialize Azure Vision Service.
        
        Args:
            endpoint: Azure Computer Vision endpoint URL
            key: Azure Computer Vision API key
        """
        self.endpoint = endpoint
        self.key = key
        
        try:
            self.client = ImageAnalysisClient(
                endpoint=endpoint,
                credential=AzureKeyCredential(key)
            )
            logger.info("Azure Vision Service initialized")
        
        except Exception as e:
            logger.error(f"Failed to initialize Azure Vision Service: {e}")
            raise
    
    def analyze_diagram(self, image_data):
        """
        Analyze an architecture diagram to extract Azure services.
        
        Args:
            image_data: Binary image data
        
        Returns:
            dict: Analysis results containing detected text, objects, and tags
        """
        try:
            logger.info("Starting diagram analysis with Computer Vision")
            
            # Analyze image with multiple visual features
            result = self.client.analyze(
                image_data=image_data,
                visual_features=[
                    VisualFeatures.CAPTION,
                    VisualFeatures.READ,
                    VisualFeatures.TAGS,
                    VisualFeatures.OBJECTS,
                    VisualFeatures.DENSE_CAPTIONS
                ]
            )
            
            analysis_result = {
                'caption': None,
                'dense_captions': [],
                'text_blocks': [],
                'tags': [],
                'objects': [],
                'confidence_scores': {}
            }
            
            # Extract main caption
            if result.caption:
                analysis_result['caption'] = {
                    'text': result.caption.text,
                    'confidence': result.caption.confidence
                }
                analysis_result['confidence_scores']['caption'] = result.caption.confidence
                logger.info(f"Caption: {result.caption.text} (confidence: {result.caption.confidence:.2f})")
            
            # Extract dense captions (detailed descriptions of image regions)
            if result.dense_captions:
                for caption in result.dense_captions.list:
                    analysis_result['dense_captions'].append({
                        'text': caption.text,
                        'confidence': caption.confidence,
                        'bounding_box': {
                            'x': caption.bounding_box.x,
                            'y': caption.bounding_box.y,
                            'w': caption.bounding_box.width,
                            'h': caption.bounding_box.height
                        }
                    })
                logger.info(f"Found {len(result.dense_captions.list)} dense captions")
            
            # Extract text using OCR (Read API)
            if result.read:
                for block in result.read.blocks:
                    for line in block.lines:
                        text_content = line.text
                        analysis_result['text_blocks'].append({
                            'text': text_content,
                            'bounding_polygon': [
                                {'x': point.x, 'y': point.y} 
                                for point in line.bounding_polygon
                            ]
                        })
                        logger.debug(f"Detected text: {text_content}")
                
                logger.info(f"Extracted {len(analysis_result['text_blocks'])} text blocks")
            
            # Extract tags (general image tags)
            if result.tags:
                for tag in result.tags.list:
                    if tag.confidence > 0.5:  # Filter by confidence
                        analysis_result['tags'].append({
                            'name': tag.name,
                            'confidence': tag.confidence
                        })
                logger.info(f"Found {len(analysis_result['tags'])} high-confidence tags")
            
            # Extract detected objects
            if result.objects:
                for obj in result.objects.list:
                    analysis_result['objects'].append({
                        'name': obj.tags[0].name if obj.tags else 'unknown',
                        'confidence': obj.tags[0].confidence if obj.tags else 0.0,
                        'bounding_box': {
                            'x': obj.bounding_box.x,
                            'y': obj.bounding_box.y,
                            'w': obj.bounding_box.width,
                            'h': obj.bounding_box.height
                        }
                    })
                logger.info(f"Detected {len(analysis_result['objects'])} objects")
            
            # Calculate overall confidence
            all_confidences = []
            if analysis_result['caption']:
                all_confidences.append(analysis_result['caption']['confidence'])
            all_confidences.extend([tag['confidence'] for tag in analysis_result['tags']])
            all_confidences.extend([obj['confidence'] for obj in analysis_result['objects']])
            
            if all_confidences:
                analysis_result['confidence_scores']['overall'] = sum(all_confidences) / len(all_confidences)
            else:
                analysis_result['confidence_scores']['overall'] = 0.0
            
            logger.info(f"Analysis complete. Overall confidence: {analysis_result['confidence_scores']['overall']:.2f}")
            
            return analysis_result
        
        except AzureError as e:
            logger.error(f"Azure Vision API error: {e}")
            raise
        
        except Exception as e:
            logger.error(f"Failed to analyze diagram: {e}")
            raise
    
    def extract_azure_services(self, analysis_result):
        """
        Extract Azure service names from analysis results.
        
        Args:
            analysis_result: Result from analyze_diagram()
        
        Returns:
            list: List of detected Azure services with their metadata
        """
        detected_services = []
        all_text = []
        
        # Collect all detected text
        all_text.extend([block['text'].lower() for block in analysis_result.get('text_blocks', [])])
        if analysis_result.get('caption'):
            all_text.append(analysis_result['caption']['text'].lower())
        all_text.extend([dc['text'].lower() for dc in analysis_result.get('dense_captions', [])])
        all_text.extend([tag['name'].lower() for tag in analysis_result.get('tags', [])])
        
        # Azure service keywords mapping
        from ..models.azure_service_mapping import AZURE_SERVICE_KEYWORDS
        
        # Search for Azure services in text
        for text in all_text:
            for service_name, keywords in AZURE_SERVICE_KEYWORDS.items():
                for keyword in keywords:
                    if keyword.lower() in text:
                        if service_name not in [s['name'] for s in detected_services]:
                            detected_services.append({
                                'name': service_name,
                                'detected_via': keyword,
                                'context': text[:100]  # First 100 chars of context
                            })
                            logger.info(f"Detected Azure service: {service_name} (via '{keyword}')")
                        break
        
        return detected_services
    
    def check_health(self):
        """
        Check if vision service is healthy.
        
        Returns:
            bool: True if healthy, False otherwise
        """
        try:
            # Simple connectivity check - we can't make a real call without image data
            # So we just verify the client is initialized
            return self.client is not None and self.endpoint and self.key
        
        except Exception as e:
            logger.error(f"Vision health check failed: {e}")
            return False
