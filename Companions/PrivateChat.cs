using System.Net.Http;
using System.Net.Http.Json;
using System.Text.Json;
namespace Glowharp;

static class PrivateChat
{
    static readonly HttpClient Client = new(new HttpClientHandler {AllowAutoRedirect=false,UseProxy=false}) {
        Timeout=TimeSpan.FromSeconds(115), MaxResponseContentBufferSize=256*1024
    };
    internal static async Task<string?> Answer(string? prompt,CancellationToken token,string? model="qwen3.5:4b")
    {
        if(model is not ("qwen3.5:2b" or "qwen3.5:4b" or "qwen3.5:9b")) return null;
        if(string.IsNullOrWhiteSpace(prompt) || prompt.Length>4000) return null;
        try {
            using var response=await Client.PostAsJsonAsync("http://127.0.0.1:11434/api/generate",new {
                model,stream=false,think=false,prompt,
                system="Answer or edit text only. You cannot run commands or access devices.",
                options=new { num_predict=2048 }
            },token);
            response.EnsureSuccessStatusCode();
            var json=await response.Content.ReadFromJsonAsync<JsonElement>(cancellationToken:token);
            if(json.TryGetProperty("done_reason",out var reason) && reason.GetString()=="length") return null;
            return json.GetProperty("response").GetString();
        } catch(Exception) { return null; }
    }
}
