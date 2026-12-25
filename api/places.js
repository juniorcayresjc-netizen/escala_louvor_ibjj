// Pesquisa de endereços e locais usando Photon (OpenStreetMap), sem chave ou faturamento.
module.exports = async function handler(req, res) {
  if (req.method !== "POST") {
    res.setHeader("Allow", "POST");
    return res.status(405).json({ error: "Método não permitido." });
  }

  const query = typeof req.body?.query === "string" ? req.body.query.trim() : "";
  if (query.length < 3 || query.length > 200) {
    return res.status(400).json({ error: "Digite pelo menos 3 caracteres para pesquisar." });
  }

  try {
    const url = new URL("https://photon.komoot.io/api/");
    url.searchParams.set("q", query);
    url.searchParams.set("limit", "6");
    url.searchParams.set("lang", "pt");

    const photonResponse = await fetch(url, {
      headers: { "User-Agent": "EscalaDeLouvor/1.0 (local search)" }
    });
    if (!photonResponse.ok) {
      console.error("Photon search failed:", photonResponse.status);
      return res.status(502).json({ error: "O serviço de pesquisa de locais está indisponível no momento." });
    }

    const data = await photonResponse.json();
    const suggestions = (data.features || []).map(feature => {
      const p = feature.properties || {};
      const parts = [
        p.name,
        p.street && p.housenumber ? p.street + ", " + p.housenumber : p.street,
        p.suburb,
        p.city || p.town || p.village,
        p.state,
        p.country
      ].filter(Boolean);
      return { text: [...new Set(parts)].join(", ") };
    }).filter(item => item.text).slice(0, 6);

    return res.status(200).json({ suggestions });
  } catch (error) {
    console.error("Local search failed:", error);
    return res.status(502).json({ error: "Não foi possível pesquisar locais agora." });
  }
};
