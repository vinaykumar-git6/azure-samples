/**
 * Represents the workspace resource returned by the APIC data plane.
 * GET https://{hostname}/workspaces/{workspaceName}
 */
export interface WorkspaceProfile {
  /** Workspace resource name, e.g. "default" */
  name?: string;
  /** Display title of the workspace / portal */
  title?: string;
  /** Human-readable description of the workspace / portal */
  description?: string;
  /** Some APIC data-plane versions nest properties here */
  properties?: {
    title?: string;
    description?: string;
    displayName?: string;
  };
}
