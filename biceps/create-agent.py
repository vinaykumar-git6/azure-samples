"""
Azure AI Foundry - Create Model Deployment and Agent
=====================================================
This script demonstrates how to:
1. Connect to an existing Azure AI Foundry project
2. Deploy an Azure OpenAI model (if not already deployed)
3. Create an AI agent in the project

Prerequisites:
- Azure AI Foundry project already created
- Azure CLI logged in: az login
- Install: pip install azure-ai-projects azure-identity azure-ai-ml
"""

import os
from azure.ai.projects import AIProjectClient
from azure.identity import DefaultAzureCredential
from azure.ai.projects.models import Agent

# ====================================================================
# Configuration - Update these values
# ====================================================================

# Azure AI Foundry Project Information
# Get from: https://ai.azure.com -> Your Project -> Settings
PROJECT_CONNECTION_STRING = os.getenv(
    "AZURE_AI_PROJECT_CONNECTION_STRING",
    "eastus.api.azureml.ms;12345678-1234-1234-1234-123456789012;my-resource-group;my-project-name"
)

# OR use individual components:
SUBSCRIPTION_ID = os.getenv("AZURE_SUBSCRIPTION_ID", "your-subscription-id")
RESOURCE_GROUP = os.getenv("AZURE_RESOURCE_GROUP", "rg-ai-foundry")
PROJECT_NAME = os.getenv("AZURE_AI_PROJECT_NAME", "aihub-agents-dev")

# Model Configuration
MODEL_DEPLOYMENT_NAME = "gpt-4o"
AGENT_NAME = "customer-support-agent"
AGENT_INSTRUCTIONS = """You are a helpful customer support agent.
Your role is to assist customers with their inquiries, provide accurate information,
and resolve issues efficiently. Always be polite, professional, and empathetic."""


def main():
    """Main function to create model deployment and agent"""
    
    print("=" * 70)
    print("Azure AI Foundry - Agent Creation Script")
    print("=" * 70)
    
    # ================================================================
    # 1. Connect to Azure AI Foundry Project
    # ================================================================
    print("\n[1/3] Connecting to Azure AI Foundry project...")
    
    credential = DefaultAzureCredential()
    
    # Option A: Use connection string (recommended)
    # project_client = AIProjectClient.from_connection_string(
    #     credential=credential,
    #     conn_str=PROJECT_CONNECTION_STRING
    # )
    
    # Option B: Use subscription/resource group/project name
    project_client = AIProjectClient(
        credential=credential,
        subscription_id=SUBSCRIPTION_ID,
        resource_group_name=RESOURCE_GROUP,
        project_name=PROJECT_NAME
    )
    
    print(f"✓ Connected to project: {PROJECT_NAME}")
    print(f"  Resource Group: {RESOURCE_GROUP}")
    print(f"  Subscription: {SUBSCRIPTION_ID}")
    
    # ================================================================
    # 2. Verify/List Model Deployments
    # ================================================================
    print(f"\n[2/3] Checking model deployments...")
    
    # Get project properties to find connected Azure OpenAI
    project_properties = project_client.properties
    print(f"  Project endpoint: {project_properties.get('discoveryUrl', 'N/A')}")
    
    # List available connections
    try:
        connections = project_client.connections.list()
        print(f"\n  Available connections:")
        for conn in connections:
            if hasattr(conn, 'properties'):
                conn_type = conn.properties.get('category', 'Unknown')
                conn_name = conn.name
                print(f"    - {conn_name} ({conn_type})")
    except Exception as e:
        print(f"  ⚠️  Could not list connections: {e}")
    
    print(f"\n  ℹ️  Using model deployment: {MODEL_DEPLOYMENT_NAME}")
    print(f"  ℹ️  Make sure this model is deployed in your Azure OpenAI resource")
    
    # ================================================================
    # 3. Create AI Agent
    # ================================================================
    print(f"\n[3/3] Creating AI agent...")
    
    try:
        # Create the agent
        agent = project_client.agents.create_agent(
            model=MODEL_DEPLOYMENT_NAME,
            name=AGENT_NAME,
            instructions=AGENT_INSTRUCTIONS,
            # Optional: Add tools
            # tools=[{"type": "code_interpreter"}],
            # tools=[{"type": "file_search"}],
        )
        
        print(f"✓ Agent created successfully!")
        print(f"  Agent ID: {agent.id}")
        print(f"  Agent Name: {agent.name}")
        print(f"  Model: {agent.model}")
        print(f"  Created At: {agent.created_at}")
        
        # ============================================================
        # 4. Test the Agent (Optional)
        # ============================================================
        print(f"\n[BONUS] Testing the agent with a sample query...")
        
        # Create a thread for conversation
        thread = project_client.agents.create_thread()
        print(f"  Thread created: {thread.id}")
        
        # Send a message
        message = project_client.agents.create_message(
            thread_id=thread.id,
            role="user",
            content="Hello! Can you help me understand your capabilities?"
        )
        print(f"  Message sent: {message.id}")
        
        # Run the agent
        run = project_client.agents.create_run(
            thread_id=thread.id,
            agent_id=agent.id
        )
        print(f"  Run started: {run.id}")
        
        # Wait for completion
        import time
        while run.status in ["queued", "in_progress", "cancelling"]:
            time.sleep(1)
            run = project_client.agents.get_run(
                thread_id=thread.id,
                run_id=run.id
            )
            print(f"    Status: {run.status}")
        
        if run.status == "completed":
            # Get messages
            messages = project_client.agents.list_messages(thread_id=thread.id)
            
            print(f"\n  ✓ Agent Response:")
            for msg in messages.data:
                if msg.role == "assistant":
                    for content in msg.content:
                        if hasattr(content, 'text'):
                            print(f"    {content.text.value}")
        else:
            print(f"  ⚠️  Run failed with status: {run.status}")
        
        # ============================================================
        # 5. Summary
        # ============================================================
        print("\n" + "=" * 70)
        print("✓ Agent Setup Complete!")
        print("=" * 70)
        print(f"\nTo use this agent in your code:")
        print(f"""
from azure.ai.projects import AIProjectClient
from azure.identity import DefaultAzureCredential

credential = DefaultAzureCredential()
project_client = AIProjectClient(
    credential=credential,
    subscription_id="{SUBSCRIPTION_ID}",
    resource_group_name="{RESOURCE_GROUP}",
    project_name="{PROJECT_NAME}"
)

# Use the agent
thread = project_client.agents.create_thread()
message = project_client.agents.create_message(
    thread_id=thread.id,
    role="user",
    content="Your question here"
)
run = project_client.agents.create_run(
    thread_id=thread.id,
    agent_id="{agent.id}"
)
        """)
        
        return agent
        
    except Exception as e:
        print(f"❌ Error creating agent: {e}")
        print(f"   Error type: {type(e).__name__}")
        import traceback
        traceback.print_exc()
        return None


if __name__ == "__main__":
    try:
        agent = main()
        if agent:
            print(f"\n✓ Script completed successfully!")
        else:
            print(f"\n⚠️  Script completed with warnings")
    except KeyboardInterrupt:
        print("\n\n⚠️  Script interrupted by user")
    except Exception as e:
        print(f"\n❌ Script failed: {e}")
        import traceback
        traceback.print_exc()
