import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2.57.4";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization, X-Client-Info, Apikey",
};

const KIE_API_KEY = "ab56639348ebfcdbaac2f1a267f30ba4";
const KIE_BASE = "https://api.kie.ai";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

function dataUrlToBytes(dataUrl: string): { bytes: Uint8Array; mime: string } {
  const match = dataUrl.match(/^data:([^;]+);base64,(.+)$/);
  if (!match) throw new Error("Invalid data URL");
  const mime = match[1];
  const b64 = match[2];
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return { bytes, mime };
}

async function uploadReferenceImage(dataUrl: string): Promise<string> {
  const { bytes, mime } = dataUrlToBytes(dataUrl);
  const ext = mime === "image/png" ? "png" : mime === "image/webp" ? "webp" : "jpg";
  const path = `generated/${Date.now()}-${Math.random().toString(36).slice(2, 10)}.${ext}`;

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

  const { error } = await supabase.storage
    .from("reference-images")
    .upload(path, bytes, { contentType: mime, upsert: true });

  if (error) throw new Error(`Storage upload failed: ${error.message}`);

  const { data } = supabase.storage.from("reference-images").getPublicUrl(path);
  return data.publicUrl;
}

async function mirrorRemoteImage(remoteUrl: string): Promise<string | null> {
  try {
    const res = await fetch(remoteUrl);
    if (!res.ok) return null;
    const contentType = res.headers.get("content-type") || "image/png";
    const buf = new Uint8Array(await res.arrayBuffer());
    const ext = contentType.includes("jpeg") || contentType.includes("jpg") ? "jpg"
      : contentType.includes("webp") ? "webp" : "png";
    const path = `outputs/${Date.now()}-${Math.random().toString(36).slice(2, 10)}.${ext}`;
    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
    const { error } = await supabase.storage
      .from("reference-images")
      .upload(path, buf, { contentType, upsert: true });
    if (error) return null;
    const { data } = supabase.storage.from("reference-images").getPublicUrl(path);
    return data.publicUrl;
  } catch {
    return null;
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 200, headers: corsHeaders });
  }

  try {
    const url = new URL(req.url);
    const pathname = url.pathname;

    // GET /kie-image-generate/download?url=xxx  — proxy download to bypass CORS
    if (req.method === "GET" && pathname.endsWith("/download")) {
      const target = url.searchParams.get("url");
      if (!target) {
        return new Response(JSON.stringify({ error: "Missing url" }), {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      const res = await fetch(target);
      if (!res.ok) {
        return new Response(JSON.stringify({ error: "Failed to fetch image" }), {
          status: 502,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      const contentType = res.headers.get("content-type") || "image/png";
      return new Response(res.body, {
        headers: {
          ...corsHeaders,
          "Content-Type": contentType,
          "Content-Disposition": `attachment; filename="galerix-${Date.now()}.${contentType.includes("jpeg") ? "jpg" : contentType.includes("webp") ? "webp" : "png"}"`,
          "Cache-Control": "public, max-age=3600",
        },
      });
    }

    // GET /kie-image-generate/status?taskId=xxx  — poll task status
    if (req.method === "GET" && pathname.endsWith("/status")) {
      const taskId = url.searchParams.get("taskId");
      if (!taskId) {
        return new Response(JSON.stringify({ error: "Missing taskId" }), {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      const res = await fetch(`${KIE_BASE}/api/v1/jobs/recordInfo?taskId=${taskId}`, {
        headers: {
          Authorization: `Bearer ${KIE_API_KEY}`,
          "Content-Type": "application/json",
        },
      });

      const json = await res.json();
      const data = json?.data;
      const state = data?.state;

      if (state === "success") {
        let imageUrl = "";
        try {
          const resultJson = JSON.parse(data.resultJson || "{}");
          if (resultJson?.resultUrls?.length > 0) imageUrl = resultJson.resultUrls[0];
          else if (resultJson?.imageUrls?.length > 0) imageUrl = resultJson.imageUrls[0];
          else if (resultJson?.output?.length > 0) imageUrl = resultJson.output[0];
          else if (resultJson?.images?.length > 0) imageUrl = resultJson.images[0];
          else if (resultJson?.imageUrl) imageUrl = resultJson.imageUrl;
          else if (resultJson?.url) imageUrl = resultJson.url;
          else if (resultJson?.image) imageUrl = resultJson.image;
        } catch {
          // resultJson parse failed
        }

        // Fallback: check data.output directly
        if (!imageUrl && data?.output) {
          if (Array.isArray(data.output) && data.output.length > 0) {
            imageUrl = data.output[0];
          } else if (typeof data.output === "string") {
            imageUrl = data.output;
          }
        }

        if (!imageUrl) {
          return new Response(
            JSON.stringify({ status: "failed", error: "No image URL in result" }),
            { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }

        // Mirror to permanent Supabase Storage so downloads work without CORS issues
        // and the image never expires when KIE's tempfile URL is purged.
        const mirroredUrl = await mirrorRemoteImage(imageUrl);
        const finalUrl = mirroredUrl || imageUrl;

        return new Response(JSON.stringify({ status: "done", url: finalUrl, originalUrl: imageUrl }), {
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      if (state === "failed" || state === "error") {
        return new Response(
          JSON.stringify({ status: "failed", error: data?.failMsg || "Generation failed" }),
          { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      return new Response(JSON.stringify({ status: "processing", state: state ?? "pending" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // POST /kie-image-generate  — create task
    // Accepts either reference_image_data (single base64 or array) OR image_url (pre-uploaded URL)
    const body = await req.json();
    const { model, prompt, aspect_ratio, reference_image_data, reference_images_data } = body;
    let { image_url } = body;
    const imageUrls: string[] = [];

    if (!model || !prompt) {
      return new Response(JSON.stringify({ error: "Missing model or prompt" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // Handle multiple reference images (array)
    if (reference_images_data && Array.isArray(reference_images_data)) {
      for (const imgData of reference_images_data) {
        if (typeof imgData === "string") {
          if (imgData.startsWith("data:")) {
            const uploaded = await uploadReferenceImage(imgData);
            imageUrls.push(uploaded);
          } else if (imgData.startsWith("http")) {
            imageUrls.push(imgData);
          }
        }
      }
    }

    // Handle single reference image (backward compat)
    if (imageUrls.length === 0 && !image_url && reference_image_data && typeof reference_image_data === "string") {
      if (reference_image_data.startsWith("data:")) {
        image_url = await uploadReferenceImage(reference_image_data);
        imageUrls.push(image_url);
      } else if (reference_image_data.startsWith("http")) {
        image_url = reference_image_data;
        imageUrls.push(image_url);
      }
    }

    if (!image_url && imageUrls.length > 0) {
      image_url = imageUrls[0];
    }

    // Build input payload per model's expected field name
    const inputPayload: Record<string, unknown> = {
      prompt,
    };

    // Determine effective model — switch to image-edit variant when references provided
    let effectiveModel = model;
    if (image_url) {
      if (model === "google/nano-banana") {
        effectiveModel = "google/nano-banana-edit";
      } else if (model === "gpt-image-2-text-to-image") {
        effectiveModel = "gpt-image-2-image-to-image";
      }
    }

    // Set parameters per model based on KIE API docs
    if (effectiveModel === "nano-banana-pro") {
      inputPayload.aspect_ratio = aspect_ratio || "1:1";
      inputPayload.resolution = "1K";
      inputPayload.output_format = "png";
      inputPayload.image_input = image_url ? (imageUrls.length > 0 ? imageUrls : [image_url]) : [];
    } else if (effectiveModel === "gpt-image-2-image-to-image") {
      inputPayload.aspect_ratio = aspect_ratio || "auto";
      inputPayload.input_urls = imageUrls.length > 0 ? imageUrls : [image_url];
    } else if (effectiveModel === "gpt-image-2-text-to-image") {
      inputPayload.aspect_ratio = aspect_ratio || "auto";
    } else if (effectiveModel === "google/nano-banana-edit") {
      inputPayload.image_size = aspect_ratio || "1:1";
      inputPayload.output_format = "png";
      inputPayload.image_urls = imageUrls.length > 0 ? imageUrls : [image_url];
    } else if (effectiveModel === "google/nano-banana") {
      inputPayload.image_size = aspect_ratio || "1:1";
      inputPayload.output_format = "png";
    } else {
      inputPayload.aspect_ratio = aspect_ratio || "1:1";
      if (image_url) {
        inputPayload.image_url = image_url;
      }
    }

    const createRes = await fetch(`${KIE_BASE}/api/v1/jobs/createTask`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${KIE_API_KEY}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: effectiveModel,
        input: inputPayload,
      }),
    });

    const createJson = await createRes.json();

    if (createJson?.code !== 200 || !createJson?.data?.taskId) {
      return new Response(
        JSON.stringify({
          error: createJson?.msg || "Failed to create task",
          detail: createJson,
          debug: { effectiveModel, hasImage: !!image_url },
        }),
        { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    return new Response(
      JSON.stringify({
        taskId: createJson.data.taskId,
        model: effectiveModel,
        usedImage: !!image_url,
      }),
      { headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  } catch (err) {
    return new Response(
      JSON.stringify({ error: err instanceof Error ? err.message : "Unknown error" }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});


