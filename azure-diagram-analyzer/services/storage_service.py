"""
Azure Blob Storage Service

Handles uploading diagrams and JSON results to Azure Blob Storage.
"""

import logging
import json
from azure.storage.blob import BlobServiceClient, ContentSettings
from azure.core.exceptions import AzureError

logger = logging.getLogger(__name__)


class AzureStorageService:
    """Service for interacting with Azure Blob Storage."""
    
    def __init__(self, connection_string, container_name):
        """
        Initialize Azure Storage Service.
        
        Args:
            connection_string: Azure Storage connection string
            container_name: Name of the container for storing diagrams
        """
        self.connection_string = connection_string
        self.container_name = container_name
        
        try:
            self.blob_service_client = BlobServiceClient.from_connection_string(connection_string)
            self.container_client = self.blob_service_client.get_container_client(container_name)
            
            # Create container if it doesn't exist
            try:
                self.container_client.create_container()
                logger.info(f"Container '{container_name}' created")
            except Exception as e:
                if "ContainerAlreadyExists" not in str(e):
                    logger.warning(f"Container creation note: {e}")
            
            logger.info(f"Azure Storage Service initialized with container: {container_name}")
        
        except Exception as e:
            logger.error(f"Failed to initialize Azure Storage Service: {e}")
            raise
    
    def upload_blob(self, blob_name, data, content_type='image/png'):
        """
        Upload a blob to Azure Storage.
        
        Args:
            blob_name: Name of the blob
            data: Binary data to upload
            content_type: MIME type of the content
        
        Returns:
            str: URL of the uploaded blob
        """
        try:
            blob_client = self.container_client.get_blob_client(blob_name)
            
            content_settings = ContentSettings(content_type=content_type)
            
            blob_client.upload_blob(
                data,
                overwrite=True,
                content_settings=content_settings
            )
            
            blob_url = blob_client.url
            logger.info(f"Blob uploaded successfully: {blob_name}")
            
            return blob_url
        
        except AzureError as e:
            logger.error(f"Failed to upload blob {blob_name}: {e}")
            raise
    
    def upload_json(self, blob_name, json_data):
        """
        Upload JSON data to Azure Storage.
        
        Args:
            blob_name: Name of the blob
            json_data: Dictionary to be converted to JSON
        
        Returns:
            str: URL of the uploaded blob
        """
        try:
            json_string = json.dumps(json_data, indent=2)
            json_bytes = json_string.encode('utf-8')
            
            return self.upload_blob(blob_name, json_bytes, content_type='application/json')
        
        except Exception as e:
            logger.error(f"Failed to upload JSON {blob_name}: {e}")
            raise
    
    def download_blob(self, blob_name):
        """
        Download a blob from Azure Storage.
        
        Args:
            blob_name: Name of the blob
        
        Returns:
            bytes: Blob content
        """
        try:
            blob_client = self.container_client.get_blob_client(blob_name)
            blob_data = blob_client.download_blob()
            
            return blob_data.readall()
        
        except AzureError as e:
            logger.error(f"Failed to download blob {blob_name}: {e}")
            raise
    
    def list_blobs(self, prefix=None):
        """
        List blobs in the container.
        
        Args:
            prefix: Optional prefix to filter blobs
        
        Returns:
            list: List of blob names
        """
        try:
            blobs = self.container_client.list_blobs(name_starts_with=prefix)
            return [blob.name for blob in blobs]
        
        except AzureError as e:
            logger.error(f"Failed to list blobs: {e}")
            raise
    
    def delete_blob(self, blob_name):
        """
        Delete a blob from Azure Storage.
        
        Args:
            blob_name: Name of the blob to delete
        """
        try:
            blob_client = self.container_client.get_blob_client(blob_name)
            blob_client.delete_blob()
            logger.info(f"Blob deleted: {blob_name}")
        
        except AzureError as e:
            logger.error(f"Failed to delete blob {blob_name}: {e}")
            raise
    
    def check_health(self):
        """
        Check if storage service is healthy.
        
        Returns:
            bool: True if healthy, False otherwise
        """
        try:
            # Try to list blobs as a health check
            list(self.container_client.list_blobs(results_per_page=1))
            return True
        except Exception as e:
            logger.error(f"Storage health check failed: {e}")
            return False
