// A fake HttpMessageHandler for the tests. It serves canned responses by route, from a queue and/or a byte
// payload that honours Range, can fail or stall once part-way through a body, and records every
// request. It never calls back into PowerShell: handler threads have no runspace.
// Written in C# 5 so Windows PowerShell 5.1 can compile it.
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace DlTest
{
    public sealed class RecordedRequest
    {
        public string Method { get; set; }
        public string Uri { get; set; }
        public string Range { get; set; }
        public string Body { get; set; }
        public string ContentType { get; set; }
        public Dictionary<string, string> Headers { get; set; }
    }

    public sealed class FakeResponse
    {
        public FakeResponse()
        {
            Status = 200;
            Body = new byte[0];
            ContentType = "";
            Location = "";
            ContentDisposition = "";
            RetryAfterSeconds = -1;
            Headers = new Dictionary<string, string>();
        }

        public Dictionary<string, string> Headers { get; private set; }

        public int Status { get; set; }
        public byte[] Body { get; set; }
        public string ContentType { get; set; }
        public string Location { get; set; }
        public string ContentDisposition { get; set; }
        public double RetryAfterSeconds { get; set; }
        // Fail the request with a network error.
        public bool Fault { get; set; }
        // Never answer; the request ends only when its timeout cancels it.
        public bool Hang { get; set; }
        // End the request the way an expired timeout does, without the wait.
        public bool TimeOut { get; set; }
    }

    // A response body that can fail or stall once after FailAfter / StallAfter bytes, and that
    // ends early after TruncateAfter bytes while the declared length stays the full one.
    public sealed class FakeBodyStream : Stream
    {
        private readonly byte[] data;
        private readonly int start;
        private readonly int length;
        private readonly long failAfter;
        private readonly long stallAfter;
        private readonly long truncateAfter;
        private readonly TaskCompletionSource<int> stall = new TaskCompletionSource<int>();
        private int position;

        public FakeBodyStream(byte[] data, int start, long failAfter, long stallAfter, long truncateAfter)
        {
            this.data = data;
            this.start = start;
            this.length = data.Length - start;
            this.failAfter = failAfter;
            this.stallAfter = stallAfter;
            this.truncateAfter = truncateAfter;
        }

        private int Allowed()
        {
            long limit = length;
            if (truncateAfter >= 0 && truncateAfter < limit) { limit = truncateAfter; }
            if (failAfter >= 0 && failAfter < limit) { limit = failAfter; }
            if (stallAfter >= 0 && stallAfter < limit) { limit = stallAfter; }
            return (int)limit;
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            int allowed = Allowed();
            if (position >= allowed)
            {
                if (failAfter >= 0 && position >= failAfter) { throw new IOException("injected failure"); }
                if (stallAfter >= 0 && position >= stallAfter) { return stall.Task.Result; }
                return 0;
            }
            int n = Math.Min(count, allowed - position);
            Array.Copy(data, start + position, buffer, offset, n);
            position += n;
            return n;
        }

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken)
        {
            if (stallAfter >= 0 && position >= stallAfter && position >= Allowed())
            {
                return stall.Task;
            }
            return Task.FromResult(Read(buffer, offset, count));
        }

        protected override void Dispose(bool disposing)
        {
            stall.TrySetCanceled();
            base.Dispose(disposing);
        }

        public override bool CanRead { get { return true; } }
        public override bool CanSeek { get { return false; } }
        public override bool CanWrite { get { return false; } }
        public override long Length { get { throw new NotSupportedException(); } }
        public override long Position { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
        public override void SetLength(long value) { throw new NotSupportedException(); }
        public override void Write(byte[] buffer, int offset, int count) { throw new NotSupportedException(); }
    }

    public sealed class FakeRoute
    {
        public string Pattern;
        public readonly Queue<FakeResponse> Responses = new Queue<FakeResponse>();
    }

    public sealed class FakeHandler : HttpMessageHandler
    {
        private readonly List<FakeRoute> routes = new List<FakeRoute>();
        private readonly Queue<FakeResponse> queue = new Queue<FakeResponse>();
        private readonly List<RecordedRequest> requests = new List<RecordedRequest>();
        private readonly object gate = new object();

        public FakeHandler()
        {
            FailAfterBytes = -1;
            StallAfterBytes = -1;
            TruncateAfterBytes = -1;
        }

        // Served (with Range support) when the queue is empty.
        public byte[] Payload { get; set; }
        // Answer a Range request with 200 and the whole payload.
        public bool IgnoreRange { get; set; }
        // One-shot: the next payload body throws an IOException after this many bytes.
        public long FailAfterBytes { get; set; }
        // One-shot: the next payload body stalls after this many bytes.
        public long StallAfterBytes { get; set; }
        // Every payload body ends after this many bytes while declaring its full length.
        public long TruncateAfterBytes { get; set; }

        public void Enqueue(FakeResponse response)
        {
            lock (gate) { queue.Enqueue(response); }
        }

        // The pattern is matched against "METHOD absolute-URI\nbody"; the route's last response is reused.
        public void AddRoute(string pattern, FakeResponse response)
        {
            lock (gate)
            {
                FakeRoute route = routes.Find(r => r.Pattern == pattern);
                if (route == null)
                {
                    route = new FakeRoute();
                    route.Pattern = pattern;
                    routes.Add(route);
                }
                route.Responses.Enqueue(response);
            }
        }

        public RecordedRequest[] GetRequests()
        {
            lock (gate) { return requests.ToArray(); }
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            lock (gate)
            {
                RecordedRequest recorded = Record(request);
                requests.Add(recorded);
                string text = recorded.Method + " " + request.RequestUri.AbsoluteUri + "\n" + (recorded.Body ?? "");
                FakeRoute route = routes.Find(r => Regex.IsMatch(text, r.Pattern));
                if (route != null)
                {
                    FakeResponse next = route.Responses.Count > 1 ? route.Responses.Dequeue() : route.Responses.Peek();
                    return Answer(request, next, cancellationToken);
                }
                if (queue.Count > 0) { return Answer(request, queue.Dequeue(), cancellationToken); }
                if (Payload != null) { return Task.FromResult(FromPayload(request)); }
            }
            throw new InvalidOperationException("FakeHandler has no response queued for " + request.RequestUri);
        }

        private static Task<HttpResponseMessage> Answer(HttpRequestMessage request, FakeResponse canned, CancellationToken cancellationToken)
        {
            TaskCompletionSource<HttpResponseMessage> source = new TaskCompletionSource<HttpResponseMessage>();
            if (canned.Fault) { source.SetException(new HttpRequestException("injected network failure")); }
            else if (canned.TimeOut) { source.SetCanceled(); }
            else if (canned.Hang) { cancellationToken.Register(() => source.TrySetCanceled()); }
            else { source.SetResult(Canned(request, canned)); }
            return source.Task;
        }

        private static RecordedRequest Record(
HttpRequestMessage request)
        {
            RecordedRequest recorded = new RecordedRequest();
            recorded.Method = request.Method.Method;
            recorded.Uri = request.RequestUri.ToString();
            recorded.Headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (KeyValuePair<string, IEnumerable<string>> header in request.Headers)
            {
                recorded.Headers[header.Key] = string.Join(",", header.Value);
            }
            if (request.Headers.Range != null) { recorded.Range = request.Headers.Range.ToString(); }
            if (request.Content != null)
            {
                recorded.Body = request.Content.ReadAsStringAsync().Result;
                recorded.ContentType = request.Content.Headers.ContentType.ToString();
            }
            return recorded;
        }

        private static HttpResponseMessage Canned(HttpRequestMessage request, FakeResponse canned)
        {
            HttpResponseMessage response = new HttpResponseMessage((HttpStatusCode)canned.Status);
            response.RequestMessage = request;
            response.Content = new ByteArrayContent(canned.Body);
            if (canned.ContentType.Length > 0)
            {
                response.Content.Headers.ContentType = MediaTypeHeaderValue.Parse(canned.ContentType);
            }
            if (canned.ContentDisposition.Length > 0) { response.Content.Headers.TryAddWithoutValidation("Content-Disposition", canned.ContentDisposition); }
            if (canned.Location.Length > 0) { response.Headers.Location = new Uri(canned.Location, UriKind.RelativeOrAbsolute); }
            foreach (KeyValuePair<string, string> header in canned.Headers) { response.Headers.TryAddWithoutValidation(header.Key, header.Value); }
            if (canned.RetryAfterSeconds >= 0)
            {
                response.Headers.RetryAfter = new RetryConditionHeaderValue(TimeSpan.FromSeconds(canned.RetryAfterSeconds));
            }
            return response;
        }

        private HttpResponseMessage FromPayload(HttpRequestMessage request)
        {
            long total = Payload.Length;
            long from = 0;
            bool ranged = request.Headers.Range != null && !IgnoreRange;
            if (ranged)
            {
                foreach (RangeItemHeaderValue item in request.Headers.Range.Ranges)
                {
                    from = item.From.HasValue ? item.From.Value : 0;
                }
            }
            if (ranged && from >= total)
            {
                HttpResponseMessage rejected = new HttpResponseMessage(HttpStatusCode.RequestedRangeNotSatisfiable);
                rejected.RequestMessage = request;
                rejected.Content = new ByteArrayContent(new byte[0]);
                rejected.Content.Headers.ContentRange = new ContentRangeHeaderValue(total);
                return rejected;
            }
            return Ranged(request, ranged, (int)from, total);
        }

        private HttpResponseMessage Ranged(HttpRequestMessage request, bool ranged, int from, long total)
        {
            HttpResponseMessage response = new HttpResponseMessage(ranged ? HttpStatusCode.PartialContent : HttpStatusCode.OK);
            response.RequestMessage = request;
            response.Content = new StreamContent(new FakeBodyStream(Payload, from, FailAfterBytes, StallAfterBytes, TruncateAfterBytes));
            response.Content.Headers.ContentLength = total - from;
            if (ranged) { response.Content.Headers.ContentRange = new ContentRangeHeaderValue(from, total - 1, total); }
            FailAfterBytes = -1;
            StallAfterBytes = -1;
            return response;
        }
    }
}
