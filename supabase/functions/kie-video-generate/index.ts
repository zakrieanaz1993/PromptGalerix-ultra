import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2.57.4";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization, X-Client-Info, Apikey",
};

const KIE_API_KEY = Deno.env.get("KIE_API_KEY") || "ab56639348ebfcdbaac2f1a267f30ba4";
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

function getExtFromMime(mime: string): string {
  if (mime.includes("png")) return "png";
  if (mime.includes("webp")) return "webp";
  if (mime.includes("mp4") || mime.includes("video")) return "mp4";
  if (mime.includes("webm")) return "webm";
  if (mime.includes("mp3") || mime.includes("mpeg")) return "mp3";
  if (mime.includes("wav")) return "wav";
  if (mime.includes("ogg")) return "ogg";
  return "jpg";
}

async function uploadMediaFile(dataUrl: string, folder: string): Promise<string> {
  const { bytes, mime } = dataUrlToBytes(dataUrl);
  const ext = getExtFromMime(mime);
  const path = `${folder}/${Date.now()}-${Math.random().toString(36).slice(2, 10)}.${ext}`;

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

  const { error } = await supabase.storage
    .from("reference-images")
    .upload(path, bytes, { contentType: mime, upsert: true });

  if (error) throw new Error(`Storage upload failed: ${error.message}`);

  const { data } = supabase.storage.from("reference-images").getPublicUrl(path);
  return data.publicUrl;
}

async function uploadToKie(dataUrl: string): Promise<string> {
  const ext = getExtFromMime(dataUrl.match(/^data:([^;]+);base64/)?.[1] || "image/jpeg");
  const fileName = `veo-ref-${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`;

  const res = await fetch("https://kieai.redpandaai.co/api/file-base64-upload", {
    method: "POST",
    headers: {
      Authorization: `Bearer ${KIE_API_KEY}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      base64Data: dataUrl,
      uploadPath: "veo-references",
      fileName,
    }),
  });

  const json = await res.json();
  if (!json?.data?.fileUrl) {
    throw new Error(`KIE file upload failed: ${json?.msg || "Unknown error"}`);
  }
  return json.data.fileUrl;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 200, headers: corsHeaders });
  }

  try {
    const url = new URL(req.url);
    const pathname = url.pathname;

    // GET /kie-video-generate/status?taskId=xxx&model=xxx — poll task status
    if (req.method === "GET" && pathname.endsWith("/status")) {
      const taskId = url.searchParams.get("taskId");
      const modelParam = url.searchParams.get("model") || "";
      if (!taskId) {
        return new Response(JSON.stringify({ error: "Missing taskId" }), {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      const isVeo = modelParam === "veo3_fast" || modelParam.startsWith("veo");

      // Veo uses a different status endpoint
      const statusEndpoint = isVeo
        ? `${KIE_BASE}/api/v1/veo/record-info?taskId=${taskId}`
        : `${KIE_BASE}/api/v1/jobs/recordInfo?taskId=${taskId}`;

      const res = await fetch(statusEndpoint, {
        headers: {
          Authorization: `Bearer ${KIE_API_KEY}`,
          "Content-Type": "application/json",
        },
      });

      const json = await res.json();
      const data = json?.data;

      // ─── Veo status parsing ──────────────────────────────────────────────
      if (isVeo) {
        const successFlag = data?.successFlag;

        if (successFlag === 1) {
          let videoUrl = "";
          const resp = data?.response;
          if (resp?.resultUrls?.length > 0) videoUrl = resp.resultUrls[0];
          else if (resp?.originUrls?.length > 0) videoUrl = resp.originUrls[0];

          if (!videoUrl) {
            return new Response(
              JSON.stringify({ status: "failed", error: "No video URL in Veo result", raw: data }),
              { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
            );
          }

          return new Response(JSON.stringify({ status: "done", url: videoUrl }), {
            headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }

        if (successFlag === 2 || successFlag === 3) {
          return new Response(
            JSON.stringify({ status: "failed", error: data?.errorMessage || "Veo generation failed" }),
            { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }

        return new Response(JSON.stringify({ status: "processing", state: "generating" }), {
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      // ─── Generic model status parsing ────────────────────────────────────
      const state = data?.state;

      if (state === "success") {
        let videoUrl = "";
        try {
          const resultJson = JSON.parse(data.resultJson || "{}");
          if (resultJson?.resultUrls?.length > 0) videoUrl = resultJson.resultUrls[0];
          else if (resultJson?.videoUrls?.length > 0) videoUrl = resultJson.videoUrls[0];
          else if (resultJson?.output?.length > 0) videoUrl = resultJson.output[0];
          else if (resultJson?.videos?.length > 0) videoUrl = resultJson.videos[0];
          else if (resultJson?.videoUrl) videoUrl = resultJson.videoUrl;
          else if (resultJson?.url) videoUrl = resultJson.url;
          else if (resultJson?.video) videoUrl = resultJson.video;
          else if (resultJson?.result) videoUrl = typeof resultJson.result === "string" ? resultJson.result : (resultJson.result?.url || resultJson.result?.video || "");
        } catch {
          // resultJson parse failed
        }

        if (!videoUrl && data?.output) {
          if (Array.isArray(data.output) && data.output.length > 0) {
            videoUrl = data.output[0];
          } else if (typeof data.output === "string") {
            videoUrl = data.output;
          }
        }

        if (!videoUrl && data?.resultUrl) {
          videoUrl = data.resultUrl;
        }

        if (!videoUrl && data?.result) {
          if (typeof data.result === "string") videoUrl = data.result;
          else if (data.result?.url) videoUrl = data.result.url;
          else if (data.result?.video) videoUrl = data.result.video;
        }

        // Last resort: search all string values in data for a URL ending in .mp4
        if (!videoUrl) {
          const findVideoUrl = (obj: unknown): string => {
            if (!obj || typeof obj !== "object") return "";
            for (const val of Object.values(obj as Record<string, unknown>)) {
              if (typeof val === "string" && (val.endsWith(".mp4") || val.endsWith(".webm") || val.includes("video"))) {
                if (val.startsWith("http")) return val;
              }
              if (Array.isArray(val)) {
                for (const item of val) {
                  if (typeof item === "string" && item.startsWith("http") && (item.includes("video") || item.endsWith(".mp4") || item.endsWith(".webm"))) return item;
                }
              }
            }
            return "";
          };
          videoUrl = findVideoUrl(data);
          if (!videoUrl) {
            try {
              const parsed = JSON.parse(data.resultJson || "{}");
              videoUrl = findVideoUrl(parsed);
            } catch { /* ignore */ }
          }
        }

        if (!videoUrl) {
          return new Response(
            JSON.stringify({ status: "failed", error: "No video URL in result", raw: data }),
            { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }

        return new Response(JSON.stringify({ status: "done", url: videoUrl }), {
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      if (state === "fail" || state === "failed" || state === "error") {
        return new Response(
          JSON.stringify({ status: "failed", error: data?.failMsg || "Generation failed" }),
          { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      return new Response(JSON.stringify({ status: "processing", state: state ?? "pending" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // POST /kie-video-generate — create video task
    const body = await req.json();
    const {
      model,
      prompt,
      aspect_ratio,
      duration,
      resolution,
      reference_images_data,
      reference_video_data,
      reference_audio_data,
      first_frame_data,
      last_frame_data,
    } = body;

    if (!model) {
      return new Response(JSON.stringify({ error: "Missing model" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (!prompt && model !== "infinitalk/from-audio") {
      return new Response(JSON.stringify({ error: "Missing prompt" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    // Upload reference images
    const imageUrls: string[] = [];
    if (reference_images_data && Array.isArray(reference_images_data)) {
      for (const imgData of reference_images_data) {
        if (typeof imgData === "string") {
          if (imgData.startsWith("data:")) {
            const uploaded = await uploadMediaFile(imgData, "video-refs");
            imageUrls.push(uploaded);
          } else if (imgData.startsWith("http")) {
            imageUrls.push(imgData);
          }
        }
      }
    }

    // Upload reference video
    let videoUrl = "";
    if (reference_video_data && typeof reference_video_data === "string") {
      if (reference_video_data.startsWith("data:")) {
        videoUrl = await uploadMediaFile(reference_video_data, "video-refs");
      } else if (reference_video_data.startsWith("http")) {
        videoUrl = reference_video_data;
      }
    }

    // Upload reference audio
    let audioUrl = "";
    if (reference_audio_data && typeof reference_audio_data === "string") {
      if (reference_audio_data.startsWith("data:")) {
        audioUrl = await uploadMediaFile(reference_audio_data, "audio-refs");
      } else if (reference_audio_data.startsWith("http")) {
        audioUrl = reference_audio_data;
      }
    }

    // Upload first/last frame images
    let firstFrameUrl = "";
    let lastFrameUrl = "";
    if (first_frame_data && typeof first_frame_data === "string") {
      if (first_frame_data.startsWith("data:")) {
        firstFrameUrl = await uploadMediaFile(first_frame_data, "video-frames");
      } else if (first_frame_data.startsWith("http")) {
        firstFrameUrl = first_frame_data;
      }
    }
    if (last_frame_data && typeof last_frame_data === "string") {
      if (last_frame_data.startsWith("data:")) {
        lastFrameUrl = await uploadMediaFile(last_frame_data, "video-frames");
      } else if (last_frame_data.startsWith("http")) {
        lastFrameUrl = last_frame_data;
      }
    }

    // ─── Handle Veo 3 (separate endpoint) ────────────────────────────────────
    if (model === "veo3_fast") {
      const veoPayload: Record<string, unknown> = {
        prompt,
        model: "veo3_fast",
        aspect_ratio: aspect_ratio || "16:9",
        enableTranslation: true,
      };

      // Upload images to KIE hosting (fallback to Supabase storage)
      async function uploadImageForVeo(dataUrl: string): Promise<string> {
        try {
          return await uploadToKie(dataUrl);
        } catch {
          return await uploadMediaFile(dataUrl, "veo-refs");
        }
      }

      // Collect all image URLs for Veo
      const veoImageUrls: string[] = [];

      // Process reference images
      if (reference_images_data && Array.isArray(reference_images_data)) {
        for (const imgData of reference_images_data) {
          if (typeof imgData === "string" && imgData.startsWith("data:")) {
            const url = await uploadImageForVeo(imgData);
            veoImageUrls.push(url);
          } else if (typeof imgData === "string" && imgData.startsWith("http")) {
            veoImageUrls.push(imgData);
          }
        }
      }

      // Process first/last frames
      let veoFirstFrame = "";
      let veoLastFrame = "";
      if (first_frame_data && typeof first_frame_data === "string") {
        if (first_frame_data.startsWith("data:")) {
          veoFirstFrame = await uploadImageForVeo(first_frame_data);
        } else if (first_frame_data.startsWith("http")) {
          veoFirstFrame = first_frame_data;
        }
      }
      if (last_frame_data && typeof last_frame_data === "string") {
        if (last_frame_data.startsWith("data:")) {
          veoLastFrame = await uploadImageForVeo(last_frame_data);
        } else if (last_frame_data.startsWith("http")) {
          veoLastFrame = last_frame_data;
        }
      }

      // Merge all images
      const allVeoImages: string[] = [];
      if (veoFirstFrame) allVeoImages.push(veoFirstFrame);
      if (veoLastFrame) allVeoImages.push(veoLastFrame);
      for (const url of veoImageUrls) {
        if (!allVeoImages.includes(url)) allVeoImages.push(url);
      }

      // Determine generation type
      if (veoFirstFrame && veoLastFrame) {
        veoPayload.generationType = "FIRST_AND_LAST_FRAMES_2_VIDEO";
        veoPayload.imageUrls = [veoFirstFrame, veoLastFrame];
      } else if (allVeoImages.length > 0) {
        // Use FIRST_AND_LAST_FRAMES_2_VIDEO for all ratios (most reliable)
        veoPayload.generationType = "FIRST_AND_LAST_FRAMES_2_VIDEO";
        veoPayload.imageUrls = allVeoImages.slice(0, 2);
      } else {
        veoPayload.generationType = "TEXT_2_VIDEO";
      }

      const veoRes = await fetch(`${KIE_BASE}/api/v1/veo/generate`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${KIE_API_KEY}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify(veoPayload),
      });

      const veoJson = await veoRes.json();

      if (!veoJson?.data?.taskId) {
        return new Response(
          JSON.stringify({ error: veoJson?.msg || "Failed to create Veo task", detail: veoJson }),
          { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      return new Response(
        JSON.stringify({ taskId: veoJson.data.taskId, model: "veo3_fast", usedImage: allVeoImages.length > 0 }),
        { headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ─── Handle Infinitalk (lipsync from audio) ──────────────────────────────
    if (model === "infinitalk/from-audio") {
      if (!audioUrl || !imageUrls.length) {
        return new Response(
          JSON.stringify({ error: "Infinitalk memerlukan gambar wajah dan fail audio" }),
          { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      const inputPayload: Record<string, unknown> = {
        image_url: imageUrls[0],
        audio_url: audioUrl,
        prompt: prompt || "",
        resolution: body.resolution || "720p",
      };

      const createRes = await fetch(`${KIE_BASE}/api/v1/jobs/createTask`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${KIE_API_KEY}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ model: "infinitalk/from-audio", input: inputPayload }),
      });

      const createJson = await createRes.json();

      if (createJson?.code !== 200 || !createJson?.data?.taskId) {
        return new Response(
          JSON.stringify({ error: createJson?.msg || "Failed to create Infinitalk task", detail: createJson }),
          { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      return new Response(
        JSON.stringify({ taskId: createJson.data.taskId, model: "infinitalk/from-audio", usedImage: true }),
        { headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ─── Handle Kling Motion Control ─────────────────────────────────────────
    if (model === "kling-2.6/motion-control") {
      const inputPayload: Record<string, unknown> = { prompt };
      inputPayload.duration = String(duration || "5");

      if (videoUrl) inputPayload.video_url = videoUrl;
      if (imageUrls.length > 0) inputPayload.image_urls = imageUrls;

      const createRes = await fetch(`${KIE_BASE}/api/v1/jobs/createTask`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${KIE_API_KEY}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ model: "kling-2.6/motion-control", input: inputPayload }),
      });

      const createJson = await createRes.json();

      if (createJson?.code !== 200 || !createJson?.data?.taskId) {
        return new Response(
          JSON.stringify({ error: createJson?.msg || "Failed to create motion control task", detail: createJson }),
          { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
      }

      return new Response(
        JSON.stringify({ taskId: createJson.data.taskId, model: "kling-2.6/motion-control", usedImage: imageUrls.length > 0 }),
        { headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    // ─── Standard models (Grok, Kling text/image-to-video) ───────────────────
    const inputPayload: Record<string, unknown> = { prompt };

    if (model === "grok-imagine/text-to-video") {
      inputPayload.aspect_ratio = aspect_ratio || "16:9";
      inputPayload.mode = "normal";
      inputPayload.duration = String(duration || "6");
      inputPayload.resolution = resolution || "480p";
    } else if (model === "kling-2.6/text-to-video") {
      inputPayload.aspect_ratio = aspect_ratio || "16:9";
      inputPayload.duration = String(duration || "5");
      inputPayload.sound = false;
    }

    // Determine if we should use image-to-video variant
    let effectiveModel = model;

    // First/last frame support for Kling and Grok
    if (firstFrameUrl && model === "kling-2.6/text-to-video") {
      effectiveModel = "kling-2.6/image-to-video";
      inputPayload.image_urls = [firstFrameUrl];
      if (lastFrameUrl) inputPayload.tail_image_url = lastFrameUrl;
    } else if (firstFrameUrl && model === "grok-imagine/text-to-video") {
      effectiveModel = "grok-imagine/image-to-video";
      inputPayload.image_urls = [firstFrameUrl];
    } else if (imageUrls.length > 0) {
      if (model === "grok-imagine/text-to-video") {
        effectiveModel = "grok-imagine/image-to-video";
        inputPayload.image_urls = imageUrls;
      } else if (model === "kling-2.6/text-to-video") {
        effectiveModel = "kling-2.6/image-to-video";
        inputPayload.image_urls = imageUrls;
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
          error: createJson?.msg || "Failed to create video task",
          detail: createJson,
          debug: { effectiveModel, hasImage: imageUrls.length > 0 },
        }),
        { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }

    return new Response(
      JSON.stringify({
        taskId: createJson.data.taskId,
        model: effectiveModel,
        usedImage: imageUrls.length > 0,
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


