package com.github.catvod.spider;

import android.content.Context;

import com.github.catvod.crawler.Spider;

import java.net.URLEncoder;
import java.util.HashMap;
import java.util.List;

import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.Response;

import org.json.JSONArray;
import org.json.JSONObject;

/**
 * W-338 stage-0 sample: our own minimal CatVod spider, written the way real JAR spiders are
 * (OkHttp + org.json, blocking). `ext` is the base URL of the fake site in ../server.
 */
public class W338Sample extends Spider {

    private final OkHttpClient client = new OkHttpClient();
    private String base;

    @Override
    public void init(Context context, String extend) {
        base = extend.endsWith("/") ? extend.substring(0, extend.length() - 1) : extend;
        context.getSharedPreferences("w338", 0).edit().putLong("inits", 1).apply();
    }

    private JSONObject get(String path) throws Exception {
        Request request = new Request.Builder().url(base + path).header("User-Agent", "W338Sample").build();
        try (Response response = client.newCall(request).execute()) {
            if (!response.isSuccessful()) throw new IllegalStateException("HTTP " + response.code() + " " + path);
            return new JSONObject(response.body().string());
        }
    }

    @Override
    public String homeContent(boolean filter) throws Exception {
        JSONObject home = get("/home.json");
        JSONArray classes = new JSONArray();
        classes.put(new JSONObject().put("type_id", "1").put("type_name", "電影"));
        classes.put(new JSONObject().put("type_id", "2").put("type_name", "劇集"));
        return new JSONObject().put("class", classes).put("list", home.getJSONArray("list")).toString();
    }

    @Override
    public String categoryContent(String tid, String pg, boolean filter, HashMap<String, String> extend) throws Exception {
        JSONObject page = get("/category-" + tid + "-" + pg + ".json");
        return page.put("page", Integer.parseInt(pg)).put("pagecount", 2).toString();
    }

    @Override
    public String searchContent(String key, boolean quick, String pg) throws Exception {
        JSONObject all = get("/search.json?wd=" + URLEncoder.encode(key, "UTF-8"));
        JSONArray hits = new JSONArray();
        JSONArray list = all.getJSONArray("list");
        for (int i = 0; i < list.length(); i++) {
            if (list.getJSONObject(i).getString("vod_name").contains(key)) hits.put(list.getJSONObject(i));
        }
        return new JSONObject().put("list", hits).toString();
    }

    @Override
    public String detailContent(List<String> ids) throws Exception {
        return get("/detail-" + ids.get(0) + ".json").toString();
    }

    @Override
    public String playerContent(String flag, String id, List<String> vipFlags) throws Exception {
        return new JSONObject().put("parse", 0).put("url", id).toString();
    }
}
