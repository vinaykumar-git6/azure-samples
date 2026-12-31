export type FilterType = 'kind' | 'lifecycleStage' | 'lineofbusiness' | 'externalapi';

export interface FilterMetadata {
  label: string;
  options: Array<{ value: string; label: string }>;
  /** Optional custom OData filter expression builder. Defaults to `{type} eq '{value}'` */
  buildFilterExpression?: (value: string) => string;
}

export interface ActiveFilterData {
  type: FilterType;
  value: string;
}
