import { FilterMetadata, FilterType } from '@/types/apiFilters';

export const ApiFilterParameters: Record<FilterType, FilterMetadata> = {
  kind: {
    label: 'API type',
    options: [
      { value: 'rest', label: 'REST' },
      { value: 'mcp', label: 'MCP' },
      { value: 'a2a', label: 'A2A' },
      { value: 'graphql', label: 'GraphQL' },
      { value: 'grpc', label: 'gRPC' },
      { value: 'soap', label: 'SOAP' },
      { value: 'webhook', label: 'Webhook' },
      { value: 'websocket', label: 'WebSocket' },
    ],
  },
  lifecycleStage: {
    label: 'Lifecycle',
    options: [
      { value: 'design', label: 'Design' },
      { value: 'development', label: 'Development' },
      { value: 'testing', label: 'Testing' },
      { value: 'preview', label: 'Preview' },
      { value: 'production', label: 'Production' },
      { value: 'deprecated', label: 'Deprecated' },
      { value: 'retired', label: 'Retired' },
    ],
  },
  lineofbusiness: {
    label: 'Line of Business',
    options: [
      { value: 'Consumer Banking', label: 'Consumer Banking' },
      { value: 'Corporate Banking', label: 'Corporate Banking' },
      { value: 'Risk and Complaince', label: 'Risk and Compliance' },
      { value: 'Core Banking', label: 'Core Banking' },
    ],
    buildFilterExpression: (value: string) => `customProperties/lineofbusiness/any(l: l eq '${value}')`,
  },
  externalapi: {
    label: 'External API',
    options: [
      { value: 'true', label: 'Yes' },
      { value: 'false', label: 'No' },
    ],
    buildFilterExpression: (value: string) => `customProperties/externalapi eq ${value}`,
  },
};
