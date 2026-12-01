package sample;

/** Stand-in for com.github.catvod.crawler.Spider: text in, text out. */
public abstract class Spider {
    public void init(String extend) {
    }

    public abstract String homeContent(boolean filter) throws Exception;

    public abstract String categoryContent(String tid, String pg) throws Exception;

    public abstract String playerContent(String flag, String id) throws Exception;
}
