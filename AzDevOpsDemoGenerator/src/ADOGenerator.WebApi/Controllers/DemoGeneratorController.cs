using ADOGenerator.WebApi.Contracts;
using ADOGenerator.WebApi.Services;
using Microsoft.AspNetCore.Mvc;

namespace ADOGenerator.WebApi.Controllers
{
    [ApiController]
    [Route("api/[controller]")]
    [Produces("application/json")]
    public class DemoGeneratorController : ControllerBase
    {
        private readonly DemoGeneratorService _service;
        private readonly ILogger<DemoGeneratorController> _logger;

        public DemoGeneratorController(DemoGeneratorService service, ILogger<DemoGeneratorController> logger)
        {
            _service = service;
            _logger = logger;
        }

        /// <summary>
        /// Health check endpoint.
        /// </summary>
        [HttpGet("health")]
        public IActionResult Health()
        {
            return Ok(new HealthResponse
            {
                Status = "Healthy",
                Timestamp = DateTime.UtcNow
            });
        }

        /// <summary>
        /// Lists all available demo templates.
        /// </summary>
        [HttpGet("templates")]
        public IActionResult ListTemplates()
        {
            var result = _service.ListTemplates();
            return Ok(result);
        }

        /// <summary>
        /// Lists all projects in the given Azure DevOps organization.
        /// </summary>
        [HttpPost("projects/list")]
        public async Task<IActionResult> ListProjects([FromBody] ListProjectsRequest request)
        {
            var result = await _service.ListProjectsAsync(request);
            return Ok(result);
        }

        /// <summary>
        /// Creates a new Azure DevOps project from a demo template.
        /// This is the equivalent of Option 1 in the CLI tool.
        /// </summary>
        /// <remarks>
        /// Sample request:
        ///
        ///     POST /api/demogenerator/projects/create
        ///     {
        ///         "auth": {
        ///             "accessToken": "your-pat-here",
        ///             "organizationName": "contoso",
        ///             "authScheme": "Basic"
        ///         },
        ///         "projectName": "MyDemoProject",
        ///         "templateName": "SmartHotel360",
        ///         "acceptExtensionLicense": true
        ///     }
        ///
        /// </remarks>
        [HttpPost("projects/create")]
        public IActionResult CreateProject([FromBody] CreateProjectRequest request)
        {
            _logger.LogInformation("CreateProject request for {ProjectName} in org {Org}",
                request.ProjectName, request.Auth?.OrganizationName);

            var result = _service.CreateProject(request);

            return result.Success ? Ok(result) : BadRequest(result);
        }

        /// <summary>
        /// Analyzes an existing Azure DevOps project to determine its structure
        /// (teams, iterations, work items, build/release definitions).
        /// </summary>
        [HttpPost("projects/analyze")]
        public IActionResult AnalyzeProject([FromBody] AnalyzeProjectRequest request)
        {
            _logger.LogInformation("AnalyzeProject request for {ProjectName}", request.ProjectName);

            var result = _service.AnalyzeProject(request);

            return result.Success ? Ok(result) : BadRequest(result);
        }

        /// <summary>
        /// Generates template artifacts from an existing project.
        /// This is the equivalent of Option 2 in the CLI tool.
        /// </summary>
        /// <remarks>
        /// Sample request:
        ///
        ///     POST /api/demogenerator/artifacts/generate
        ///     {
        ///         "auth": {
        ///             "accessToken": "your-pat-here",
        ///             "organizationName": "contoso",
        ///             "authScheme": "Basic"
        ///         },
        ///         "projectId": "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
        ///         "projectName": "ExistingProject",
        ///         "overwriteExisting": true
        ///     }
        ///
        /// </remarks>
        [HttpPost("artifacts/generate")]
        public IActionResult GenerateArtifacts([FromBody] GenerateArtifactsRequest request)
        {
            _logger.LogInformation("GenerateArtifacts request for {ProjectName}", request.ProjectName);

            var result = _service.GenerateArtifacts(request);

            return result.Success ? Ok(result) : BadRequest(result);
        }
    }
}
