namespace ADOGenerator.WebApi.Infrastructure
{
    /// <summary>
    /// Thread-safe, per-request log collector that captures messages
    /// produced by the existing ServiceExtensions.AddMessage() calls
    /// and returns them in the API response instead of writing to the console.
    /// </summary>
    public class RequestLogCollector
    {
        private readonly List<string> _logs = new();
        private readonly List<string> _errors = new();
        private readonly object _lock = new();

        public void AddLog(string message)
        {
            lock (_lock) { _logs.Add(message); }
        }

        public void AddError(string message)
        {
            lock (_lock) { _errors.Add(message); }
        }

        public List<string> GetLogs()
        {
            lock (_lock) { return new List<string>(_logs); }
        }

        public List<string> GetErrors()
        {
            lock (_lock) { return new List<string>(_errors); }
        }
    }

    /// <summary>
    /// Ambient-context holder so the existing static AddMessage extension
    /// can route messages to the current request's log collector.
    /// </summary>
    public static class RequestLogContext
    {
        private static readonly AsyncLocal<RequestLogCollector> _current = new();

        public static RequestLogCollector Current
        {
            get => _current.Value;
            set => _current.Value = value;
        }
    }
}
