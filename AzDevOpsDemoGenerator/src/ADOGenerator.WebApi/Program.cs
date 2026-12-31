using ADOGenerator.WebApi.Services;

var builder = WebApplication.CreateBuilder(args);

// ── Configuration ──────────────────────────────────────────
builder.Configuration
    .SetBasePath(Directory.GetCurrentDirectory())
    .AddJsonFile("appsettings.json", optional: false, reloadOnChange: true)
    .AddJsonFile($"appsettings.{builder.Environment.EnvironmentName}.json", optional: true)
    .AddEnvironmentVariables();

// ── Services ───────────────────────────────────────────────
builder.Services.AddControllers();
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen(options =>
{
    options.SwaggerDoc("v1", new Microsoft.OpenApi.Models.OpenApiInfo
    {
        Title = "Azure DevOps Demo Generator API",
        Version = "v1",
        Description = "REST API for creating Azure DevOps demo projects and generating template artifacts. " +
                      "Replaces the interactive CLI with HTTP endpoints."
    });
});

// Register DemoGeneratorService as a transient (stateless per request)
builder.Services.AddTransient<DemoGeneratorService>();

// CORS – allow all origins for development; restrict in production
builder.Services.AddCors(options =>
{
    options.AddDefaultPolicy(policy =>
    {
        policy.AllowAnyOrigin()
              .AllowAnyHeader()
              .AllowAnyMethod();
    });
});

var app = builder.Build();

// ── Middleware pipeline ────────────────────────────────────
if (app.Environment.IsDevelopment())
{
    app.UseDeveloperExceptionPage();
}

// Always enable Swagger (useful even in container deployments)
app.UseSwagger();
app.UseSwaggerUI(c =>
{
    c.SwaggerEndpoint("/swagger/v1/swagger.json", "ADO Demo Generator API v1");
    c.RoutePrefix = string.Empty; // Swagger UI at root
});

app.UseCors();
app.UseAuthorization();
app.MapControllers();

Console.WriteLine("Azure DevOps Demo Generator Web API is running...");
Console.WriteLine("Swagger UI: http://localhost:5000");

app.Run();
