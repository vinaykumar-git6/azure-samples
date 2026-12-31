using System.ComponentModel.DataAnnotations;

namespace ADOGenerator.WebApi.Contracts
{
    /// <summary>
    /// Authentication details supplied in every request.
    /// Supports PAT (Basic) or Bearer token.
    /// </summary>
    public class AuthDetails
    {
        /// <summary>Personal access token or OAuth/Bearer access token.</summary>
        [Required]
        public string AccessToken { get; set; }

        /// <summary>Azure DevOps organization name (e.g. "contoso").</summary>
        [Required]
        public string OrganizationName { get; set; }

        /// <summary>"Basic" for PAT, "Bearer" for OAuth/Device-code token.</summary>
        [Required]
        public string AuthScheme { get; set; } = "Basic";
    }

    // ─────────────────────────────────────────────
    //  Create Project
    // ─────────────────────────────────────────────

    /// <summary>
    /// Request to create a new Azure DevOps project from a demo template.
    /// </summary>
    public class CreateProjectRequest
    {
        [Required]
        public AuthDetails Auth { get; set; }

        /// <summary>Name for the new project.</summary>
        [Required, MaxLength(64)]
        public string ProjectName { get; set; }

        /// <summary>Template name (must match a Name in TemplateSetting.json).</summary>
        [Required]
        public string TemplateName { get; set; }

        /// <summary>Accept extension installation and license terms. Default: true.</summary>
        public bool AcceptExtensionLicense { get; set; } = true;

        /// <summary>Optional GitHub token when the template requires GitHub fork.</summary>
        public string GitHubToken { get; set; }
    }

    public class CreateProjectResponse
    {
        public bool Success { get; set; }
        public string TrackingId { get; set; }
        public string ProjectName { get; set; }
        public string Message { get; set; }
        public List<string> Logs { get; set; } = new();
        public List<string> Errors { get; set; } = new();
    }

    // ─────────────────────────────────────────────
    //  Generate Artifacts (extract template from existing project)
    // ─────────────────────────────────────────────

    /// <summary>
    /// Request to analyze an existing project and generate template artifacts.
    /// </summary>
    public class GenerateArtifactsRequest
    {
        [Required]
        public AuthDetails Auth { get; set; }

        /// <summary>ID of the existing Azure DevOps project.</summary>
        [Required]
        public string ProjectId { get; set; }

        /// <summary>Name of the existing Azure DevOps project.</summary>
        [Required]
        public string ProjectName { get; set; }

        /// <summary>Set true to overwrite if template already exists.</summary>
        public bool OverwriteExisting { get; set; } = true;
    }

    public class GenerateArtifactsResponse
    {
        public bool Success { get; set; }
        public string TrackingId { get; set; }
        public string TemplateJson { get; set; }
        public string TemplateLocation { get; set; }
        public string Message { get; set; }
        public List<string> Logs { get; set; } = new();
        public List<string> Errors { get; set; } = new();
    }

    // ─────────────────────────────────────────────
    //  Analyze Project
    // ─────────────────────────────────────────────

    public class AnalyzeProjectRequest
    {
        [Required]
        public AuthDetails Auth { get; set; }

        [Required]
        public string ProjectId { get; set; }

        [Required]
        public string ProjectName { get; set; }
    }

    public class AnalyzeProjectResponse
    {
        public bool Success { get; set; }
        public string TrackingId { get; set; }
        public string Message { get; set; }
        public List<string> Logs { get; set; } = new();
        public List<string> Errors { get; set; } = new();
    }

    // ─────────────────────────────────────────────
    //  List Templates
    // ─────────────────────────────────────────────

    public class TemplateInfo
    {
        public string Group { get; set; }
        public string Name { get; set; }
        public string Description { get; set; }
        public string TemplateFolder { get; set; }
    }

    public class ListTemplatesResponse
    {
        public List<TemplateInfo> Templates { get; set; } = new();
    }

    // ─────────────────────────────────────────────
    //  List Projects
    // ─────────────────────────────────────────────

    public class ListProjectsRequest
    {
        [Required]
        public AuthDetails Auth { get; set; }
    }

    public class ProjectInfo
    {
        public string Id { get; set; }
        public string Name { get; set; }
    }

    public class ListProjectsResponse
    {
        public List<ProjectInfo> Projects { get; set; } = new();
    }

    // ─────────────────────────────────────────────
    //  Health
    // ─────────────────────────────────────────────

    public class HealthResponse
    {
        public string Status { get; set; }
        public DateTime Timestamp { get; set; }
    }
}
