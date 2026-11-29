import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization, X-Client-Info, Apikey",
};

interface ChatMessage {
  role: "user" | "assistant";
  content: string;
}

interface RequestBody {
  model: string;
  messages: ChatMessage[];
  userId: string;
  tokenCost: number;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 200, headers: corsHeaders });
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const supabase = createClient(supabaseUrl, serviceRoleKey);

    const { model, messages, userId, tokenCost }: RequestBody = await req.json();

    if (!model || !messages || !userId) {
      return new Response(
        JSON.stringify({ error: "Parameter tidak lengkap" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // Verify user has enough tokens
    const { data: tokenData, error: tokenErr } = await supabase
      .from("user_tokens")
      .select("balance")
      .eq("user_id", userId)
      .maybeSingle();

    if (tokenErr || !tokenData || tokenData.balance < tokenCost) {
      return new Response(
        JSON.stringify({ error: "Token tidak mencukupi. Sila top up." }),
        { status: 402, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    let reply = "";

    // Route to correct AI provider
    if (model === "gpt-4o") {
      const apiKey = Deno.env.get("OPENAI_API_KEY");
      if (!apiKey) {
        return new Response(
          JSON.stringify({ error: "OpenAI API key belum dikonfigurasi. Hubungi admin." }),
          { status: 503, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      const res = await fetch("https://api.openai.com/v1/chat/completions", {
        method: "POST",
        headers: { "Content-Type": "application/json", "Authorization": `Bearer ${apiKey}` },
        body: JSON.stringify({ model: "gpt-4o", messages, max_tokens: 1024 }),
      });
      const json = await res.json();
      if (!res.ok) throw new Error(json.error?.message ?? "OpenAI error");
      reply = json.choices?.[0]?.message?.content ?? "";

    } else if (model === "grok-3") {
      const apiKey = Deno.env.get("XAI_API_KEY");
      if (!apiKey) {
        return new Response(
          JSON.stringify({ error: "xAI (Grok) API key belum dikonfigurasi. Hubungi admin." }),
          { status: 503, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      const res = await fetch("https://api.x.ai/v1/chat/completions", {
        method: "POST",
        headers: { "Content-Type": "application/json", "Authorization": `Bearer ${apiKey}` },
        body: JSON.stringify({ model: "grok-3", messages, max_tokens: 1024 }),
      });
      const json = await res.json();
      if (!res.ok) throw new Error(json.error?.message ?? "Grok error");
      reply = json.choices?.[0]?.message?.content ?? "";

    } else if (model === "gemini-2.0-flash") {
      const apiKey = Deno.env.get("GEMINI_API_KEY");
      if (!apiKey) {
        return new Response(
          JSON.stringify({ error: "Gemini API key belum dikonfigurasi. Hubungi admin." }),
          { status: 503, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      // Convert messages to Gemini format
      const contents = messages.map((m) => ({
        role: m.role === "assistant" ? "model" : "user",
        parts: [{ text: m.content }],
      }));

      const res = await fetch(
        `https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key=${apiKey}`,
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ contents, generationConfig: { maxOutputTokens: 1024 } }),
        }
      );
      const json = await res.json();
      if (!res.ok) throw new Error(json.error?.message ?? "Gemini error");
      reply = json.candidates?.[0]?.content?.parts?.[0]?.text ?? "";

    } else {
      return new Response(
        JSON.stringify({ error: "Model tidak disokong" }),
        { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    if (!reply) throw new Error("Tiada respons daripada AI");

    // Deduct tokens
    await supabase.rpc("use_user_tokens", { p_user_id: userId, p_amount: tokenCost, p_description: `AI Chat (${model})` });

    return new Response(
      JSON.stringify({ reply }),
      { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );

  } catch (err) {
    const message = err instanceof Error ? err.message : "Ralat tidak dijangka";
    return new Response(
      JSON.stringify({ error: message }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});


