/**
 * Metadata schema definition from API Center.
 */
export interface MetadataSchema {
  /** The name/key of the metadata property. */
  name: string;
  /** JSON schema string containing the type and title. */
  schema: string;
}

/**
 * Parsed schema content from the JSON schema string.
 */
export interface ParsedMetadataSchema {
  type?: string;
  title?: string;
  /** For non-array schemas with enum values */
  oneOf?: Array<{ const: string; description?: string }>;
  /** For array schemas — item definitions */
  items?: {
    type?: string;
    oneOf?: Array<{ const: string; description?: string }>;
    enum?: string[];
  };
  [key: string]: unknown;
}

/**
 * Metadata schema with parsed schema content.
 */
export interface MetadataSchemaWithTitle {
  name: string;
  title: string;
  type?: string;
  /** Enum values extracted from the schema, if present */
  enumValues?: Array<{ value: string; label: string }>;
}
