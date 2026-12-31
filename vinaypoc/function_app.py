import azure.functions as func
import logging
import json
import os
from datetime import datetime
from azure.cosmos import CosmosClient, exceptions
from azure.identity import DefaultAzureCredential

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)

# Cosmos DB client singleton
_cosmos_client = None
_container = None

def get_cosmos_container():
    """Get or create Cosmos DB container client using Azure AD authentication."""
    global _cosmos_client, _container
    
    if _container is None:
        endpoint = os.environ.get("COSMOS_ENDPOINT")
        database_name = os.environ.get("COSMOS_DATABASE", "CustomerDB")
        container_name = os.environ.get("COSMOS_CONTAINER", "Accounts")
        
        if not endpoint:
            raise ValueError("COSMOS_ENDPOINT must be set in app settings")
        
        # Use DefaultAzureCredential for managed identity authentication
        credential = DefaultAzureCredential()
        _cosmos_client = CosmosClient(endpoint, credential=credential)
        database = _cosmos_client.get_database_client(database_name)
        _container = database.get_container_client(container_name)
        logging.info(f"Cosmos DB connected with managed identity: {database_name}/{container_name}")
    
    return _container


@app.route(route="health")
def health_check(req: func.HttpRequest) -> func.HttpResponse:
    """Health check endpoint."""
    logging.info('Health check called')
    
    response = {
        "success": True,
        "message": "Function App is healthy",
        "timestamp": datetime.utcnow().isoformat()
    }
    
    return func.HttpResponse(
        body=json.dumps(response),
        mimetype="application/json",
        status_code=200
    )


@app.route(route="customers", methods=["POST"])
def create_customer(req: func.HttpRequest) -> func.HttpResponse:
    """Create a new customer account."""
    logging.info('Create customer called')
    
    try:
        req_body = req.get_json()
        
        # Validate required fields
        if not req_body.get('id'):
            return func.HttpResponse(
                body=json.dumps({"success": False, "error": "Customer ID is required"}),
                mimetype="application/json",
                status_code=400
            )
        
        if not req_body.get('name'):
            return func.HttpResponse(
                body=json.dumps({"success": False, "error": "Customer name is required"}),
                mimetype="application/json",
                status_code=400
            )
        
        # Add timestamps
        customer = {
            "id": req_body['id'],
            "name": req_body['name'],
            "email": req_body.get('email', ''),
            "phone": req_body.get('phone', ''),
            "account_type": req_body.get('account_type', 'Standard'),
            "status": req_body.get('status', 'Active'),
            "balance": req_body.get('balance', 0.0),
            "created_at": datetime.utcnow().isoformat(),
            "updated_at": datetime.utcnow().isoformat()
        }
        
        # Save to Cosmos DB
        container = get_cosmos_container()
        created_item = container.create_item(body=customer)
        
        logging.info(f"Customer created: {customer['id']}")
        
        return func.HttpResponse(
            body=json.dumps({
                "success": True,
                "message": "Customer created successfully",
                "data": created_item
            }),
            mimetype="application/json",
            status_code=201
        )
        
    except exceptions.CosmosResourceExistsError:
        return func.HttpResponse(
            body=json.dumps({"success": False, "error": "Customer with this ID already exists"}),
            mimetype="application/json",
            status_code=409
        )
    except ValueError as e:
        logging.error(f"Validation error: {str(e)}")
        return func.HttpResponse(
            body=json.dumps({"success": False, "error": str(e)}),
            mimetype="application/json",
            status_code=400
        )
    except Exception as e:
        logging.error(f"Error creating customer: {str(e)}")
        return func.HttpResponse(
            body=json.dumps({"success": False, "error": str(e)}),
            mimetype="application/json",
            status_code=500
        )


@app.route(route="customers/{id}", methods=["GET"])
def get_customer(req: func.HttpRequest) -> func.HttpResponse:
    """Get a customer by ID."""
    customer_id = req.route_params.get('id')
    logging.info(f'Get customer called: {customer_id}')
    
    try:
        container = get_cosmos_container()
        customer = container.read_item(item=customer_id, partition_key=customer_id)
        
        return func.HttpResponse(
            body=json.dumps({
                "success": True,
                "data": customer
            }),
            mimetype="application/json",
            status_code=200
        )
        
    except exceptions.CosmosResourceNotFoundError:
        return func.HttpResponse(
            body=json.dumps({"success": False, "error": f"Customer {customer_id} not found"}),
            mimetype="application/json",
            status_code=404
        )
    except Exception as e:
        logging.error(f"Error getting customer: {str(e)}")
        return func.HttpResponse(
            body=json.dumps({"success": False, "error": str(e)}),
            mimetype="application/json",
            status_code=500
        )


@app.route(route="customers/{id}", methods=["PUT"])
def update_customer(req: func.HttpRequest) -> func.HttpResponse:
    """Update a customer account."""
    customer_id = req.route_params.get('id')
    logging.info(f'Update customer called: {customer_id}')
    
    try:
        req_body = req.get_json()
        container = get_cosmos_container()
        
        # Get existing customer
        existing_customer = container.read_item(item=customer_id, partition_key=customer_id)
        
        # Update fields
        existing_customer.update({
            k: v for k, v in req_body.items() 
            if k not in ['id', 'created_at']  # Don't allow changing ID or created_at
        })
        existing_customer['updated_at'] = datetime.utcnow().isoformat()
        
        # Save updated customer
        updated_item = container.replace_item(item=customer_id, body=existing_customer)
        
        logging.info(f"Customer updated: {customer_id}")
        
        return func.HttpResponse(
            body=json.dumps({
                "success": True,
                "message": "Customer updated successfully",
                "data": updated_item
            }),
            mimetype="application/json",
            status_code=200
        )
        
    except exceptions.CosmosResourceNotFoundError:
        return func.HttpResponse(
            body=json.dumps({"success": False, "error": f"Customer {customer_id} not found"}),
            mimetype="application/json",
            status_code=404
        )
    except Exception as e:
        logging.error(f"Error updating customer: {str(e)}")
        return func.HttpResponse(
            body=json.dumps({"success": False, "error": str(e)}),
            mimetype="application/json",
            status_code=500
        )


@app.route(route="customers", methods=["GET"])
def list_customers(req: func.HttpRequest) -> func.HttpResponse:
    """List all customers."""
    logging.info('List customers called')
    
    try:
        container = get_cosmos_container()
        
        # Query all customers
        query = "SELECT * FROM c"
        items = list(container.query_items(query=query, enable_cross_partition_query=True))
        
        return func.HttpResponse(
            body=json.dumps({
                "success": True,
                "count": len(items),
                "data": items
            }),
            mimetype="application/json",
            status_code=200
        )
        
    except Exception as e:
        logging.error(f"Error listing customers: {str(e)}")
        return func.HttpResponse(
            body=json.dumps({"success": False, "error": str(e)}),
            mimetype="application/json",
            status_code=500
        )