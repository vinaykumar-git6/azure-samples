"""
Azure Service Mapping

Maps keywords and patterns to Azure service names for diagram analysis.
"""

# Comprehensive mapping of Azure services to their common keywords/identifiers
AZURE_SERVICE_KEYWORDS = {
    # Compute Services
    "Azure Virtual Machines": ["vm", "virtual machine", "virtual machines", "compute vm"],
    "Azure App Service": ["app service", "web app", "webapp", "web apps"],
    "Azure Functions": ["functions", "function app", "serverless function"],
    "Azure Kubernetes Service": ["aks", "kubernetes", "k8s", "container orchestration"],
    "Azure Container Instances": ["aci", "container instance", "container instances"],
    "Azure Container Apps": ["container apps", "container app"],
    "Azure Batch": ["batch", "batch service"],
    "Azure Service Fabric": ["service fabric"],
    "Azure Spring Apps": ["spring apps", "spring cloud"],
    
    # Storage Services
    "Azure Storage Account": ["storage account", "blob storage", "storage"],
    "Azure Blob Storage": ["blob", "blob storage", "object storage"],
    "Azure Files": ["file share", "azure files", "files"],
    "Azure Queue Storage": ["queue", "storage queue"],
    "Azure Table Storage": ["table", "table storage"],
    "Azure Disk Storage": ["managed disk", "disk", "premium disk"],
    "Azure Data Lake Storage": ["data lake", "adls", "data lake gen2"],
    "Azure NetApp Files": ["netapp", "netapp files"],
    
    # Database Services
    "Azure SQL Database": ["sql database", "azure sql", "sql db"],
    "Azure SQL Managed Instance": ["sql managed instance", "sql mi"],
    "Azure Cosmos DB": ["cosmos", "cosmosdb", "cosmos db"],
    "Azure Database for PostgreSQL": ["postgresql", "postgres"],
    "Azure Database for MySQL": ["mysql"],
    "Azure Database for MariaDB": ["mariadb"],
    "Azure Cache for Redis": ["redis", "cache"],
    "Azure Synapse Analytics": ["synapse", "sql dw", "data warehouse"],
    
    # Networking Services
    "Azure Virtual Network": ["vnet", "virtual network", "network"],
    "Azure VPN Gateway": ["vpn gateway", "vpn"],
    "Azure ExpressRoute": ["expressroute", "express route"],
    "Azure Load Balancer": ["load balancer", "lb"],
    "Azure Application Gateway": ["application gateway", "app gateway", "appgw"],
    "Azure Front Door": ["front door", "afd"],
    "Azure Traffic Manager": ["traffic manager"],
    "Azure DNS": ["dns", "domain name system"],
    "Azure Firewall": ["firewall", "azure firewall"],
    "Azure DDoS Protection": ["ddos", "ddos protection"],
    "Azure Bastion": ["bastion"],
    "Azure Private Link": ["private link", "private endpoint"],
    "Azure NAT Gateway": ["nat gateway", "nat"],
    
    # Security & Identity
    "Azure Active Directory": ["azure ad", "aad", "active directory", "entra id"],
    "Azure Key Vault": ["key vault", "keyvault", "secrets"],
    "Azure Security Center": ["security center", "defender for cloud"],
    "Azure Sentinel": ["sentinel"],
    "Azure DDoS Protection": ["ddos protection"],
    "Azure Information Protection": ["information protection", "aip"],
    
    # AI & Machine Learning
    "Azure OpenAI Service": ["openai", "azure openai"],
    "Azure Machine Learning": ["machine learning", "ml", "aml"],
    "Azure Cognitive Services": ["cognitive services", "cognitive"],
    "Azure Computer Vision": ["computer vision", "vision"],
    "Azure Speech Service": ["speech", "speech service"],
    "Azure Language Service": ["language", "text analytics"],
    "Azure Bot Service": ["bot", "bot service"],
    "Azure AI Search": ["search", "cognitive search"],
    
    # Analytics & IoT
    "Azure Event Hubs": ["event hub", "event hubs"],
    "Azure Event Grid": ["event grid"],
    "Azure Stream Analytics": ["stream analytics"],
    "Azure Data Factory": ["data factory", "adf"],
    "Azure Databricks": ["databricks"],
    "Azure HDInsight": ["hdinsight", "hadoop", "spark"],
    "Azure IoT Hub": ["iot hub", "iot"],
    "Azure IoT Central": ["iot central"],
    "Azure Time Series Insights": ["time series insights", "tsi"],
    
    # Integration Services
    "Azure Logic Apps": ["logic apps", "logic app", "workflow"],
    "Azure Service Bus": ["service bus", "messaging"],
    "Azure API Management": ["api management", "apim"],
    "Azure Relay": ["relay"],
    
    # Monitoring & Management
    "Azure Monitor": ["monitor", "monitoring"],
    "Azure Log Analytics": ["log analytics", "logs"],
    "Azure Application Insights": ["application insights", "app insights"],
    "Azure Automation": ["automation"],
    "Azure Policy": ["policy"],
    "Azure Blueprints": ["blueprints"],
    "Azure Resource Manager": ["arm", "resource manager"],
    "Azure Arc": ["arc"],
    
    # Developer Tools
    "Azure DevOps": ["devops", "azure devops"],
    "Azure Repos": ["repos", "git"],
    "Azure Pipelines": ["pipelines", "ci/cd"],
    "Azure Artifacts": ["artifacts"],
    "Azure Test Plans": ["test plans"],
    "GitHub Actions": ["github actions"],
    
    # Media Services
    "Azure Media Services": ["media services", "media"],
    "Azure Content Delivery Network": ["cdn", "content delivery"],
    
    # Other Services
    "Azure Backup": ["backup"],
    "Azure Site Recovery": ["site recovery", "asr"],
    "Azure Migrate": ["migrate", "migration"],
    "Azure Stack": ["azure stack"],
    "Azure VMware Solution": ["vmware", "avs"],
}

# Service categories for grouping
AZURE_SERVICE_CATEGORIES = {
    "Compute": [
        "Azure Virtual Machines", "Azure App Service", "Azure Functions",
        "Azure Kubernetes Service", "Azure Container Instances",
        "Azure Container Apps", "Azure Batch", "Azure Service Fabric"
    ],
    "Storage": [
        "Azure Storage Account", "Azure Blob Storage", "Azure Files",
        "Azure Queue Storage", "Azure Table Storage", "Azure Disk Storage",
        "Azure Data Lake Storage"
    ],
    "Database": [
        "Azure SQL Database", "Azure Cosmos DB", "Azure Database for PostgreSQL",
        "Azure Database for MySQL", "Azure Cache for Redis", "Azure Synapse Analytics"
    ],
    "Networking": [
        "Azure Virtual Network", "Azure VPN Gateway", "Azure Load Balancer",
        "Azure Application Gateway", "Azure Front Door", "Azure Firewall"
    ],
    "Security": [
        "Azure Active Directory", "Azure Key Vault", "Azure Security Center",
        "Azure Sentinel"
    ],
    "AI & ML": [
        "Azure OpenAI Service", "Azure Machine Learning", "Azure Cognitive Services",
        "Azure Computer Vision"
    ],
    "Analytics": [
        "Azure Event Hubs", "Azure Stream Analytics", "Azure Data Factory",
        "Azure Databricks", "Azure Synapse Analytics"
    ],
    "Integration": [
        "Azure Logic Apps", "Azure Service Bus", "Azure API Management"
    ],
    "Monitoring": [
        "Azure Monitor", "Azure Log Analytics", "Azure Application Insights"
    ]
}

# Common connection patterns between services
SERVICE_CONNECTION_PATTERNS = [
    ("Azure App Service", "Azure SQL Database"),
    ("Azure Functions", "Azure Cosmos DB"),
    ("Azure Functions", "Azure Storage Account"),
    ("Azure Kubernetes Service", "Azure Container Registry"),
    ("Azure App Service", "Azure Key Vault"),
    ("Azure Virtual Machines", "Azure Load Balancer"),
    ("Azure Application Gateway", "Azure App Service"),
    ("Azure Front Door", "Azure Application Gateway"),
    ("Azure Event Grid", "Azure Functions"),
    ("Azure Event Hubs", "Azure Stream Analytics"),
    ("Azure Logic Apps", "Azure Service Bus"),
    ("Azure API Management", "Azure Functions"),
    ("Azure Virtual Network", "Azure VPN Gateway"),
    ("Azure Data Factory", "Azure Synapse Analytics"),
]


def get_service_category(service_name):
    """
    Get the category for an Azure service.
    
    Args:
        service_name: Name of the Azure service
    
    Returns:
        str: Category name or 'Other' if not found
    """
    for category, services in AZURE_SERVICE_CATEGORIES.items():
        if service_name in services:
            return category
    return "Other"


def get_likely_connections(detected_services):
    """
    Suggest likely connections between detected services.
    
    Args:
        detected_services: List of detected service names
    
    Returns:
        list: List of tuples representing likely connections
    """
    connections = []
    service_set = set(detected_services)
    
    for source, target in SERVICE_CONNECTION_PATTERNS:
        if source in service_set and target in service_set:
            connections.append((source, target))
    
    return connections
