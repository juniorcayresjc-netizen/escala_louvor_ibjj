// Vercel Serverless Function: Google Places API (New) autocomplete
module.exports = async function handler(req, res) {
  if (req.method !== "POST") {
    res.setHeader("Allow", "POST");
    return res.status(405).json({ error: "Método não permitido." });
  }

  const apiKey = process.env.GOOGLE_MAPS_API_KEY;
  if (!apiKey) {
    return res.status(500).json({ error: "A integração do Google Places ainda não foi configurada." });
  }

  const query = typeof req.body?.query === "string" ? req.body.query.trim() : "";
  if (query.length < 3 || query.length > 200) {
    return res.status(400).json({ error: "Digite pelo menos 3 caracteres para pesquisar." });
  }

  try {
    const googleResponse = await fetch("https://places.googleapis.com/v1/places:autocomplete", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Goog-Api-Key": apiKey,
        "X-Goog-FieldMask": "suggestions.placePrediction.text"
      },
      body: JSON.stringify({
        input: query,
        languageCode: "pt-BR",
        regionCode: "BR",
        includedRegionCodes: ["br"]
      })
    });

    const data = await googleResponse.json();
    if (!googleResponse.ok) {
      console.error("Google Places API error:", data);
      return res.status(502).json({ error: "O Google não conseguiu pesquisar agora. Confira a ativação e o faturamento da API." });
    }

    const suggestions = (data.suggestions || [])
      .map(item => item.placePrediction?.text?.text)
      .filter(Boolean)
      .slice(0, 6)
      .map(text => ({ text }));

    return res.status(200).json({ suggestions });
  } catch (error) {
    console.error("Places request failed:", error);
    return res.status(502).json({ error: "Não foi possível consultar o Google Places." });
  }
}
