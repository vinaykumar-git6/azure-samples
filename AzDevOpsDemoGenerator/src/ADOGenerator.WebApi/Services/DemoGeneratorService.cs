using ADOGenerator.IServices;
using ADOGenerator.Models;
using ADOGenerator.Services;
using ADOGenerator.WebApi.Contracts;
using ADOGenerator.WebApi.Infrastructure;
using Microsoft.Extensions.Configuration;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;

namespace ADOGenerator.WebApi.Services
{
    /// <summary>
    /// Orchestration service that replaces the interactive CLI flow in Program.cs.
    /// Each public method maps to a REST endpoint.
    /// </summary>
    public class DemoGeneratorService
    {
        private readonly IConfiguration _configuration;
        private readonly ILogger<DemoGeneratorService> _logger;

        public DemoGeneratorService(IConfiguration configuration, ILogger<DemoGeneratorService> logger)
        {
            _configuration = configuration;
            _logger = logger;
        }

        // ────────────────────────────────────────────
        //  Create Project
        // ────────────────────────────────────────────

        public CreateProjectResponse CreateProject(CreateProjectRequest request)
        {
            var collector = new RequestLogCollector();
            RequestLogContext.Current = collector;

            string id = Guid.NewGuid().ToString().Split('-')[0];

            try
            {
                // Validate project name
                var init = new Init();
                if (!init.CheckProjectName(request.ProjectName))
                {
                    return new CreateProjectResponse
                    {
                        Success = false,
                        TrackingId = id,
                        ProjectName = request.ProjectName,
                        Message = "Project name is invalid. It must be <= 64 chars and not use reserved names or special characters.",
                        Logs = collector.GetLogs(),
                        Errors = collector.GetErrors()
                    };
                }

                // Load templates
                var templatePath = Path.Combine(Directory.GetCurrentDirectory(), "Templates", "TemplateSetting.json");
                if (!File.Exists(templatePath))
                {
                    return Fail(id, request.ProjectName, "TemplateSetting.json not found.", collector);
                }

                var templateSettings = File.ReadAllText(templatePath);
                var json = JObject.Parse(templateSettings);
                var groupwiseTemplates = json["GroupwiseTemplates"];
                if (groupwiseTemplates == null)
                {
                    return Fail(id, request.ProjectName, "No templates found in TemplateSetting.json.", collector);
                }

                // Find template folder
                string templateFolder = FindTemplateFolder(groupwiseTemplates, request.TemplateName);
                if (string.IsNullOrEmpty(templateFolder))
                {
                    return Fail(id, request.ProjectName, $"Template '{request.TemplateName}' not found.", collector);
                }

                var templateFolderPath = Path.Combine(Directory.GetCurrentDirectory(), "Templates", templateFolder);
                if (!Directory.Exists(templateFolderPath))
                {
                    return Fail(id, request.ProjectName, $"Template folder '{templateFolder}' does not exist on disk.", collector);
                }

                id.AddMessage($"Template '{request.TemplateName}' resolved to folder '{templateFolder}'.");

                // Check extensions
                bool extensionNeeded = HasExtensions(templateFolder);

                // Build project model
                var project = new Project
                {
                    id = id,
                    accessToken = request.Auth.AccessToken,
                    accountName = request.Auth.OrganizationName,
                    ProjectName = request.ProjectName,
                    TemplateName = request.TemplateName,
                    selectedTemplateFolder = templateFolder,
                    SelectedTemplate = templateFolder,
                    isExtensionNeeded = extensionNeeded && request.AcceptExtensionLicense,
                    isAgreeTerms = request.AcceptExtensionLicense,
                    adoAuthScheme = request.Auth.AuthScheme,
                    GitHubToken = request.GitHubToken
                };

                // Create the project
                var projectService = new ProjectService(_configuration);
                bool result = projectService.CreateProjectEnvironment(project);

                return new CreateProjectResponse
                {
                    Success = result,
                    TrackingId = id,
                    ProjectName = request.ProjectName,
                    Message = result ? "Project created successfully." : "Project creation failed.",
                    Logs = collector.GetLogs(),
                    Errors = collector.GetErrors()
                };
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "CreateProject failed for {ProjectName}", request.ProjectName);
                return Fail(id, request.ProjectName, $"Unhandled error: {ex.Message}", collector);
            }
        }

        // ────────────────────────────────────────────
        //  Analyze Project
        // ────────────────────────────────────────────

        public AnalyzeProjectResponse AnalyzeProject(AnalyzeProjectRequest request)
        {
            var collector = new RequestLogCollector();
            RequestLogContext.Current = collector;

            string id = Guid.NewGuid().ToString().Split('-')[0];

            try
            {
                var model = new Project
                {
                    id = id,
                    accessToken = request.Auth.AccessToken,
                    accountName = request.Auth.OrganizationName,
                    ProjectId = request.ProjectId,
                    ProjectName = request.ProjectName,
                    adoAuthScheme = request.Auth.AuthScheme
                };

                ITemplateService templateService = new TemplateService(_configuration);
                bool analyzed = templateService.AnalyzeProject(model);

                return new AnalyzeProjectResponse
                {
                    Success = analyzed,
                    TrackingId = id,
                    Message = analyzed ? "Project analyzed successfully." : "Project analysis failed.",
                    Logs = collector.GetLogs(),
                    Errors = collector.GetErrors()
                };
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "AnalyzeProject failed for {ProjectName}", request.ProjectName);
                return new AnalyzeProjectResponse
                {
                    Success = false,
                    TrackingId = id,
                    Message = $"Unhandled error: {ex.Message}",
                    Logs = collector.GetLogs(),
                    Errors = collector.GetErrors()
                };
            }
        }

        // ────────────────────────────────────────────
        //  Generate Artifacts
        // ────────────────────────────────────────────

        public GenerateArtifactsResponse GenerateArtifacts(GenerateArtifactsRequest request)
        {
            var collector = new RequestLogCollector();
            RequestLogContext.Current = collector;

            string id = Guid.NewGuid().ToString().Split('-')[0];

            try
            {
                var model = new Project
                {
                    id = id,
                    accessToken = request.Auth.AccessToken,
                    accountName = request.Auth.OrganizationName,
                    ProjectId = request.ProjectId,
                    ProjectName = request.ProjectName,
                    adoAuthScheme = request.Auth.AuthScheme
                };

                ITemplateService templateService = new TemplateService(_configuration);

                // Check if template already exists
                bool exists = templateService.CheckTemplateExists(model);
                if (exists && !request.OverwriteExisting)
                {
                    return new GenerateArtifactsResponse
                    {
                        Success = false,
                        TrackingId = id,
                        Message = "Template already exists. Set OverwriteExisting=true to regenerate.",
                        Logs = collector.GetLogs(),
                        Errors = collector.GetErrors()
                    };
                }

                // Analyze first
                bool analyzed = templateService.AnalyzeProject(model);
                if (!analyzed)
                {
                    return new GenerateArtifactsResponse
                    {
                        Success = false,
                        TrackingId = id,
                        Message = "Project analysis failed. Cannot generate artifacts.",
                        Logs = collector.GetLogs(),
                        Errors = collector.GetErrors()
                    };
                }

                // Generate artifacts
                var (isGenerated, template, templateLocation) = templateService.GenerateTemplateArtifacts(model);

                if (isGenerated)
                {
                    // Auto-update template settings
                    var templatePath = Path.Combine(Directory.GetCurrentDirectory(), "Templates", "TemplateSetting.json");
                    if (File.Exists(templatePath))
                    {
                        UpdateTemplateSettings(template, id, templatePath);
                    }
                }

                return new GenerateArtifactsResponse
                {
                    Success = isGenerated,
                    TrackingId = id,
                    TemplateJson = isGenerated ? template : null,
                    TemplateLocation = isGenerated ? templateLocation : null,
                    Message = isGenerated ? "Artifacts generated successfully." : "Artifact generation failed.",
                    Logs = collector.GetLogs(),
                    Errors = collector.GetErrors()
                };
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "GenerateArtifacts failed for {ProjectName}", request.ProjectName);
                return new GenerateArtifactsResponse
                {
                    Success = false,
                    TrackingId = id,
                    Message = $"Unhandled error: {ex.Message}",
                    Logs = collector.GetLogs(),
                    Errors = collector.GetErrors()
                };
            }
        }

        // ────────────────────────────────────────────
        //  List Templates
        // ────────────────────────────────────────────

        public ListTemplatesResponse ListTemplates()
        {
            var response = new ListTemplatesResponse();
            var templatePath = Path.Combine(Directory.GetCurrentDirectory(), "Templates", "TemplateSetting.json");

            if (!File.Exists(templatePath))
                return response;

            var json = JObject.Parse(File.ReadAllText(templatePath));
            var groupwise = json["GroupwiseTemplates"];
            if (groupwise == null) return response;

            foreach (var group in groupwise)
            {
                var groupName = group["Groups"]?.ToString();
                var templates = group["Template"];
                if (templates == null) continue;

                foreach (var t in templates)
                {
                    response.Templates.Add(new TemplateInfo
                    {
                        Group = groupName,
                        Name = t["Name"]?.ToString(),
                        Description = t["Description"]?.ToString(),
                        TemplateFolder = t["TemplateFolder"]?.ToString()
                    });
                }
            }

            return response;
        }

        // ────────────────────────────────────────────
        //  List Projects
        // ────────────────────────────────────────────

        public async Task<ListProjectsResponse> ListProjectsAsync(ListProjectsRequest request)
        {
            var response = new ListProjectsResponse();

            var projectService = new ProjectService(_configuration);
            var httpResponse = projectService.GetProjects(
                request.Auth.OrganizationName,
                request.Auth.AccessToken,
                request.Auth.AuthScheme);

            if (!httpResponse.IsSuccessStatusCode)
            {
                return response;
            }

            var body = await httpResponse.Content.ReadAsStringAsync();
            var json = JObject.Parse(body);
            var projects = json["value"];

            if (projects != null)
            {
                foreach (var p in projects)
                {
                    response.Projects.Add(new ProjectInfo
                    {
                        Id = p["id"]?.ToString(),
                        Name = p["name"]?.ToString()
                    });
                }
            }

            return response;
        }

        // ────────────────────────────────────────────
        //  Private helpers
        // ────────────────────────────────────────────

        private string FindTemplateFolder(JToken groupwiseTemplates, string templateName)
        {
            foreach (var group in groupwiseTemplates)
            {
                var templates = group["Template"];
                if (templates == null) continue;

                foreach (var t in templates)
                {
                    if (string.Equals(t["Name"]?.ToString(), templateName, StringComparison.OrdinalIgnoreCase))
                    {
                        return t["TemplateFolder"]?.ToString();
                    }
                }
            }
            return null;
        }

        private bool HasExtensions(string templateFolder)
        {
            var extensionsPath = Path.Combine(Directory.GetCurrentDirectory(), "Templates", templateFolder, "Extensions.json");
            if (!File.Exists(extensionsPath)) return false;

            var content = File.ReadAllText(extensionsPath);
            if (string.IsNullOrWhiteSpace(content)) return false;

            var json = JObject.Parse(content);
            var extensions = json["Extensions"];
            return extensions != null && extensions.HasValues;
        }

        private bool UpdateTemplateSettings(string template, string id, string templatePath)
        {
            try
            {
                var templateSettings = File.ReadAllText(templatePath);
                var json = JObject.Parse(templateSettings);

                // Ensure "Custom Templates" group exists
                var groups = json["Groups"] as JArray ?? new JArray(json["Groups"]);
                if (!groups.Any(g => g.ToString().Equals("Custom Templates", StringComparison.OrdinalIgnoreCase)))
                {
                    groups.Add("Custom Templates");
                    json["Groups"] = groups;
                }

                // Merge new template
                var groupwiseTemplates = json["GroupwiseTemplates"] as JArray ?? new JArray(json["GroupwiseTemplates"]);
                var newTemplate = JObject.Parse(template);
                var newGroupwise = newTemplate["GroupwiseTemplates"];

                if (groupwiseTemplates != null && newGroupwise != null)
                {
                    foreach (var group in newGroupwise)
                    {
                        var groupName = group["Groups"]?.ToString();
                        var existing = groupwiseTemplates.FirstOrDefault(
                            g => string.Equals(g["Groups"]?.ToString(), groupName, StringComparison.OrdinalIgnoreCase));

                        if (existing != null)
                        {
                            var existingTpls = existing["Template"] as JArray ?? new JArray();
                            var newTpls = group["Template"] as JArray ?? new JArray();
                            var existingNames = existingTpls.Select(t => t["Name"]?.ToString()).ToList();

                            foreach (var t in newTpls)
                            {
                                if (!existingNames.Contains(t["Name"]?.ToString()))
                                    existingTpls.Add(t);
                            }
                        }
                        else
                        {
                            groupwiseTemplates.Add(group);
                        }
                    }
                }

                File.WriteAllText(templatePath, JsonConvert.SerializeObject(json, Formatting.Indented));
                return true;
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Failed to update template settings");
                return false;
            }
        }

        private CreateProjectResponse Fail(string id, string projectName, string message, RequestLogCollector collector)
        {
            return new CreateProjectResponse
            {
                Success = false,
                TrackingId = id,
                ProjectName = projectName,
                Message = message,
                Logs = collector.GetLogs(),
                Errors = collector.GetErrors()
            };
        }
    }
}
