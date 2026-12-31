"""
Microsoft Agent JSON Generator

Generates Microsoft Agent-compatible JSON output from vision analysis results.
"""

import logging
from datetime import datetime
from models.azure_service_mapping import get_service_category, get_likely_connections

logger = logging.getLogger(__name__)


class MicrosoftAgentJsonGenerator:
    """Generates JSON output compatible with Microsoft Agent framework."""
    
    def __init__(self):
        """Initialize the JSON generator."""
        logger.info("Microsoft Agent JSON Generator initialized")
    
    def generate(self, job_id, filename, blob_url, vision_results):
        """
        Generate Microsoft Agent-compatible JSON from vision analysis results.
        
        Args:
            job_id: Unique job identifier
            filename: Original filename
            blob_url: URL of the uploaded diagram
            vision_results: Results from Azure Vision analysis
        
        Returns:
            dict: Microsoft Agent-compatible JSON structure
        """
        try:
            logger.info(f"Generating Microsoft Agent JSON for job {job_id}")
            
            # Extract Azure services from vision results
            from services.vision_service import AzureVisionService
            
            # Create a temporary vision service instance to use the extraction method
            # (In production, this should be passed as a parameter or made static)
            detected_services_raw = self._extract_services_from_vision_results(vision_results)
            
            # Build services list with metadata
            services = []
            service_names = []
            
            for idx, service_info in enumerate(detected_services_raw):
                service_name = service_info['name']
                service_names.append(service_name)
                
                service_entry = {
                    "id": f"service_{idx + 1}",
                    "name": service_name,
                    "type": get_service_category(service_name),
                    "detected_via": service_info.get('detected_via', 'text_analysis'),
                    "confidence": self._calculate_service_confidence(service_info, vision_results),
                    "properties": {
                        "context": service_info.get('context', ''),
                        "region": "not_specified"
                    }
                }
                
                services.append(service_entry)
            
            # Determine likely connections between services
            connections = []
            likely_connections = get_likely_connections(service_names)
            
            for source_name, target_name in likely_connections:
                # Find service IDs
                source_id = next((s['id'] for s in services if s['name'] == source_name), None)
                target_id = next((s['id'] for s in services if s['name'] == target_name), None)
                
                if source_id and target_id:
                    connections.append({
                        "source": source_id,
                        "target": target_id,
                        "type": "dependency",
                        "confidence": 0.7
                    })
            
            # Build the complete JSON structure
            agent_json = {
                "metadata": {
                    "job_id": job_id,
                    "filename": filename,
                    "diagram_url": blob_url,
                    "analysis_timestamp": datetime.utcnow().isoformat() + "Z",
                    "analyzer_version": "1.0.0",
                    "confidence_score": vision_results.get('confidence_scores', {}).get('overall', 0.0)
                },
                "diagram_info": {
                    "caption": vision_results.get('caption', {}).get('text', 'Architecture Diagram') if vision_results.get('caption') else 'Architecture Diagram',
                    "caption_confidence": vision_results.get('caption', {}).get('confidence', 0.0) if vision_results.get('caption') else 0.0,
                    "detected_text_blocks": len(vision_results.get('text_blocks', [])),
                    "detected_objects": len(vision_results.get('objects', [])),
                    "detected_tags": len(vision_results.get('tags', []))
                },
                "azure_architecture": {
                    "services": services,
                    "connections": connections,
                    "service_count": len(services),
                    "connection_count": len(connections)
                },
                "raw_analysis": {
                    "text_blocks": [
                        block['text'] for block in vision_results.get('text_blocks', [])[:20]  # Limit to first 20
                    ],
                    "tags": [
                        tag['name'] for tag in vision_results.get('tags', [])[:10]  # Limit to first 10
                    ],
                    "dense_captions": [
                        dc['text'] for dc in vision_results.get('dense_captions', [])[:5]  # Limit to first 5
                    ]
                }
            }
            
            logger.info(f"Generated JSON with {len(services)} services and {len(connections)} connections")
            
            return agent_json
        
        except Exception as e:
            logger.error(f"Failed to generate Microsoft Agent JSON: {e}")
            raise
    
    def _extract_services_from_vision_results(self, vision_results):
        """
        Extract Azure services from vision analysis results.
        
        Args:
            vision_results: Vision analysis results
        
        Returns:
            list: List of detected services with metadata
        """
        from models.azure_service_mapping import AZURE_SERVICE_KEYWORDS
        
        detected_services = []
        all_text = []
        
        # Collect all detected text
        all_text.extend([block['text'].lower() for block in vision_results.get('text_blocks', [])])
        if vision_results.get('caption'):
            all_text.append(vision_results['caption']['text'].lower())
        all_text.extend([dc['text'].lower() for dc in vision_results.get('dense_captions', [])])
        all_text.extend([tag['name'].lower() for tag in vision_results.get('tags', [])])
        
        # Search for Azure services in text
        for text in all_text:
            for service_name, keywords in AZURE_SERVICE_KEYWORDS.items():
                for keyword in keywords:
                    if keyword.lower() in text:
                        if service_name not in [s['name'] for s in detected_services]:
                            detected_services.append({
                                'name': service_name,
                                'detected_via': keyword,
                                'context': text[:100]  # First 100 chars
                            })
                            logger.debug(f"Detected Azure service: {service_name} (via '{keyword}')")
                        break
        
        return detected_services
    
    def _calculate_service_confidence(self, service_info, vision_results):
        """
        Calculate confidence score for a detected service.
        
        Args:
            service_info: Service information dictionary
            vision_results: Vision analysis results
        
        Returns:
            float: Confidence score between 0 and 1
        """
        # Base confidence from vision results
        base_confidence = vision_results.get('confidence_scores', {}).get('overall', 0.5)
        
        # Boost confidence if service appears in multiple contexts
        keyword = service_info.get('detected_via', '').lower()
        appearances = 0
        
        for block in vision_results.get('text_blocks', []):
            if keyword in block['text'].lower():
                appearances += 1
        
        # Calculate final confidence
        confidence = min(base_confidence + (appearances * 0.05), 1.0)
        
        return round(confidence, 2)
    
    def validate_json(self, agent_json):
        """
        Validate the generated JSON structure.
        
        Args:
            agent_json: Generated JSON dictionary
        
        Returns:
            tuple: (is_valid, errors)
        """
        errors = []
        
        # Check required top-level keys
        required_keys = ['metadata', 'diagram_info', 'azure_architecture']
        for key in required_keys:
            if key not in agent_json:
                errors.append(f"Missing required key: {key}")
        
        # Check metadata
        if 'metadata' in agent_json:
            metadata_keys = ['job_id', 'filename', 'analysis_timestamp']
            for key in metadata_keys:
                if key not in agent_json['metadata']:
                    errors.append(f"Missing metadata key: {key}")
        
        # Check azure_architecture
        if 'azure_architecture' in agent_json:
            if 'services' not in agent_json['azure_architecture']:
                errors.append("Missing services in azure_architecture")
            elif not isinstance(agent_json['azure_architecture']['services'], list):
                errors.append("Services must be a list")
        
        is_valid = len(errors) == 0
        
        if is_valid:
            logger.info("JSON validation passed")
        else:
            logger.warning(f"JSON validation failed: {errors}")
        
        return is_valid, errors
