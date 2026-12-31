# Use the official Azure Functions Python 3.11 base image
FROM mcr.microsoft.com/azure-functions/python:4-python3.11

# Set environment variables
ENV AzureWebJobsScriptRoot=/home/site/wwwroot \
    AzureFunctionsJobHost__Logging__Console__IsEnabled=true \
    PYTHONUNBUFFERED=1

# Set working directory
WORKDIR /home/site/wwwroot

# Copy requirements first for better layer caching
COPY requirements.txt .

# Install Python dependencies
RUN pip install --no-cache-dir --upgrade pip && \
    pip install --no-cache-dir -r requirements.txt

# Copy function app code
COPY . .

# Expose the default Azure Functions port
EXPOSE 80

# The base image already sets the correct CMD
# CMD [ "/azure-functions-host/Microsoft.Azure.WebJobs.Script.WebHost" ]
