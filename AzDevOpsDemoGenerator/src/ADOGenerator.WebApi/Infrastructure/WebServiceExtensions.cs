using ADOGenerator.WebApi.Infrastructure;

namespace ADOGenerator.WebApi
{
    /// <summary>
    /// Replacement for the console-based AddMessage extension.
    /// When running inside the Web API, messages are routed to the
    /// per-request <see cref="RequestLogCollector"/> instead of Console.
    /// The file-based logging is preserved as-is.
    /// </summary>
    public static class WebServiceExtensions
    {
        private static readonly object objLock = new();

        /// <summary>
        /// Adds a message to the request log collector and optionally to disk.
        /// This mirrors the original ServiceExtensions.AddMessage but avoids
        /// Console.ReadLine / Console.ForegroundColor calls.
        /// </summary>
        public static void AddWebMessage(this string id, string message)
        {
            var collector = RequestLogContext.Current;

            // Route to collector
            if (id.EndsWith("_Errors"))
            {
                collector?.AddError(message.Trim());
            }
            else
            {
                collector?.AddLog(message.Trim());
            }

            // Persist to file (same behavior as original)
            lock (objLock)
            {
                try
                {
                    if (!Directory.Exists("Log"))
                        Directory.CreateDirectory("Log");

                    string logFilePath = Path.Combine(Directory.GetCurrentDirectory(), "Log");
                    string fileName = $"{DateTime.Now:yyyy-MM-dd}-{id}.txt";

                    if (id.EndsWith("_Errors"))
                    {
                        var errDir = Path.Combine(logFilePath, "Errors");
                        if (!Directory.Exists(errDir))
                            Directory.CreateDirectory(errDir);

                        var errFile = Path.Combine(errDir, fileName);
                        if (!File.Exists(errFile))
                            File.Create(errFile).Dispose();

                        File.AppendAllLines(errFile, new[] { message });
                    }
                    else
                    {
                        var logFile = Path.Combine(logFilePath, fileName);
                        if (!File.Exists(logFile))
                            File.Create(logFile).Dispose();

                        File.AppendAllLines(logFile, new[] { message });
                    }
                }
                catch
                {
                    // Swallow file-logging errors in the web context
                }
            }
        }
    }
}
