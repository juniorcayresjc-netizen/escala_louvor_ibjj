// Pesquisa de endereços com Nominatim / OpenStreetMap.
module.exports = async function handler(req, res) {
  if (req.method !== "POST" && req.method !== "GET") {
    res.setHeader("Allow", "GET, POST");
    return res.status(405).json({ error: "Método não permitido." });
  }

  const rawQuery = req.method === "GET" ? req.query?.query : req.body?.query;
  const query = typeof rawQuery === "string" ? rawQuery.trim() : "";
  if (query.length < 3 || query.length > 200) {
    return res.status(400).json({ error: "Digite pelo menos 3 caracteres para pesquisar." });
  }

  try {
    const url = new URL("https://nominatim.openstreetmap.org/search");
    url.searchParams.set("q", query);
    url.searchParams.set("format", "jsonv2");
    url.searchParams.set("addressdetails", "1");
    url.searchParams.set("limit", "6");
    url.searchParams.set("countrycodes", "br");
    url.searchParams.set("accept-language", "pt-BR");

    const response = await fetch(url, {
      headers: {
        "User-Agent": "EscalaDeLouvor/1.0 (https://escalalouvoribjj.vercel.app/)",
        "Accept": "application/json"
      }
    });

    if (!response.ok) {
      console.error("Nominatim search failed:", response.status);
      return res.status(502).json({ error: "O serviço de pesquisa de endereços está temporariamente indisponível. Tente novamente em instantes." });
    }

    const data = await response.json();
    const suggestions = (Array.isArray(data) ? data : [])
      .map(item => ({ text: item.display_name, houseNumber: item.address?.house_number || "" }))
      .filter(item => item.text)
      .slice(0, 6);

    return res.status(200).json({ suggestions });
  } catch (error) {
    console.error("Nominatim request failed:", error);
    return res.status(502).json({ error: "Não foi possível consultar os endereços agora." });
  }
};
