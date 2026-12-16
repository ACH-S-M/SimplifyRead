package com.example.readlyynes;

import java.io.*;
import java.util.*;
import java.util.zip.*;
import javax.xml.parsers.*;
import org.w3c.dom.*;
import org.xml.sax.*;
import org.xml.sax.helpers.DefaultHandler;

// Only plain values cross the Android/Flutter channel. Never extract a ZIP to disk.
public final class Docx {
    private static final int MB = 1024 * 1024;
    private static final String WORD = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
    private final ZipFile zip;
    private final Map<String,String> rels = new HashMap<>(), styles = new HashMap<>(), nums = new HashMap<>(), formats = new HashMap<>();
    private final Map<String,Integer> counters = new HashMap<>();
    private final List<Object> blocks = new ArrayList<>();
    private boolean partial;
    private int expanded, images, nodes;
    private long pixels;
    private final Dimensions dimensions;
    public interface Dimensions { long pixels(byte[] data); }

    public static Map<String,Object> read(File file, Dimensions dimensions) throws Exception {
        try (ZipFile z = new ZipFile(file)) {
            return new Docx(z, dimensions).parse();
        }
    }

    private Docx(ZipFile zip, Dimensions dimensions) throws IOException {
        this.zip = zip;
        this.dimensions = dimensions;
        check(zip.size() <= 2048);
        long size = 0;
        Set<String> seen = new HashSet<>();
        Enumeration<? extends ZipEntry> entries = zip.entries();
        while (entries.hasMoreElements()) {
            ZipEntry e = entries.nextElement();
            String n = e.getName();
            check(seen.add(n) && safe(n) && e.getSize() >= 0 && e.getSize() <= 16 * MB);
            size += e.getSize();
            check(size <= 48 * MB);
            if (n.endsWith(".bin") || n.startsWith("word/embeddings/")) partial = true;
        }
    }

    private static boolean safe(String path) {
        return !path.startsWith("/") && !path.contains("\\") && !path.contains(":")
            && !Arrays.asList(path.split("/")).contains("..");
    }

    private static void check(boolean ok) throws IOException {
        if (!ok) throw new IOException("DOCX_INVALID");
        if (Thread.currentThread().isInterrupted()) throw new InterruptedIOException();
    }

    private byte[] data(String name, int limit) throws Exception {
        ZipEntry entry = zip.getEntry(name);
        if (entry == null) return null;
        check(entry.getSize() <= limit);
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        CRC32 crc = new CRC32();
        try (InputStream in = zip.getInputStream(entry)) {
            byte[] buf = new byte[16384];
            int n;
            while ((n = in.read(buf)) != -1) {
                expanded += n;
                check(out.size() + n <= limit && expanded <= 48 * MB);
                out.write(buf, 0, n);
                crc.update(buf, 0, n);
            }
        }
        check(out.size() == entry.getSize() && crc.getValue() == entry.getCrc());
        return out.toByteArray();
    }

    private Element xml(String name) throws Exception {
        byte[] bytes = data(name, 5 * MB);
        if (bytes == null) return null;
        String text = new String(bytes, "UTF-8");
        check(!text.contains("<!DOCTYPE") && !text.contains("<!ENTITY") && text.indexOf(0) < 0);
        if (text.startsWith("\ufeff")) text = text.substring(1);
        // Limit depth and node count before constructing a DOM on either Android or the JVM.
        SAXParserFactory sf = SAXParserFactory.newInstance();
        sf.setNamespaceAware(true);
        sf.newSAXParser().parse(new InputSource(new StringReader(text)), new DefaultHandler() {
            int depth;
            public void startElement(String ns, String local, String q, Attributes a) throws SAXException {
                if (++depth > 64 || ++nodes > 90000 || a.getLength() > 128) throw new SAXException();
            }
            public void endElement(String ns, String local, String q) { depth--; }
            public InputSource resolveEntity(String p, String s) throws SAXException { throw new SAXException(); }
        });
        DocumentBuilderFactory f = DocumentBuilderFactory.newInstance();
        f.setNamespaceAware(true);
        f.setExpandEntityReferences(false);
        DocumentBuilder parser = f.newDocumentBuilder();
        parser.setEntityResolver((p,s) -> {throw new SAXException();});
        return parser.parse(new InputSource(new StringReader(text))).getDocumentElement();
    }

    private static List<Element> children(Element parent) {
        List<Element> result = new ArrayList<>();
        if (parent != null)
            for (Node n = parent.getFirstChild(); n != null; n = n.getNextSibling())
                if (n instanceof Element) result.add((Element)n);
        return result;
    }

    private static Element one(Element root, String tag) {
        if (root == null) return null;
        return (Element) root.getElementsByTagNameNS("*", tag).item(0);
    }

    private static String attr(Element e, String k) {
        if (e != null) {
            NamedNodeMap attrs = e.getAttributes();
            for (int i=0;i<attrs.getLength();i++) {
                Node a = attrs.item(i);
                if (k.equals(a.getLocalName())) return a.getNodeValue();
            }
        }
        return "";
    }
    private static String val(Element e, String tag) { return attr(one(e,tag),"val"); }
    private static boolean enabled(Element e, String tag) {
        return one(e,tag) != null && !Arrays.asList("0","false","off").contains(val(e,tag));
    }
    private static Map<String,Object> map(Object... entries) {
        Map<String,Object> m = new HashMap<>();
        for (int i=0;i<entries.length;i+=2) m.put((String)entries[i], entries[i+1]);
        return m;
    }

    private Map<String,Object> parse() throws Exception {
        Element types = xml("[Content_Types].xml");
        boolean word = false;
        for (Element e: children(types))
            if ("/word/document.xml".equals(attr(e,"PartName")) &&
                attr(e,"ContentType").equals("application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml")) word = true;
        check(word);
        for (Element e: children(xml("word/_rels/document.xml.rels"))) {
            String path = attr(e,"Target");
            if ("External".equalsIgnoreCase(attr(e,"TargetMode"))) { partial = true; continue; }
            if (path.startsWith("/word/")) path = path.substring(6);
            if (safe(path) && path.startsWith("media/")) rels.put(attr(e,"Id"),"word/"+path);
        }
        for (Element e: children(xml("word/styles.xml"))) styles.put(attr(e,"styleId"),val(e,"name"));
        for (Element e: children(xml("word/numbering.xml"))) {
            if ("num".equals(e.getLocalName())) nums.put(attr(e,"numId"),val(e,"abstractNumId"));
            if ("abstractNum".equals(e.getLocalName()))
                for (Element l: children(e))
                    if ("lvl".equals(l.getLocalName())) formats.put(attr(e,"abstractNumId")+":"+attr(l,"ilvl"),val(l,"numFmt"));
        }
        Element doc = xml("word/document.xml");
        check(doc != null && "document".equals(doc.getLocalName()) &&
            (WORD.equals(doc.getNamespaceURI()) || "http://purl.oclc.org/ooxml/wordprocessingml/main".equals(doc.getNamespaceURI())));
        Element body = one(doc,"body");
        check(body != null);
        for (Element e: children(body)) {
            check(blocks.size() < 15000);
            switch (e.getLocalName()) {
                case "p": paragraph(e); break;
                case "tbl": table(e); break;
                case "sectPr": case "bookmarkStart": case "bookmarkEnd": break;
                default: partial = true;
            }
        }
        check(!blocks.isEmpty());
        return map("blocks",blocks,"partial",partial);
    }

    private void table(Element table) throws IOException {
        List<List<String>> rows = new ArrayList<>();
        boolean content = false;
        for (Element row: children(table)) if ("tr".equals(row.getLocalName())) {
            List<String> cells = new ArrayList<>();
            for (Element cell: children(row)) if ("tc".equals(cell.getLocalName())) {
                StringBuilder s = new StringBuilder();
                for (Element p: children(cell)) if ("p".equals(p.getLocalName())) {
                    if (s.length()>0) s.append('\n');
                    NodeList t = p.getElementsByTagNameNS("*","t");
                    for(int i=0;i<t.getLength();i++) s.append(t.item(i).getTextContent());
                }
                if (one(cell,"drawing") != null || one(cell,"tbl") != null) partial = true;
                if (!s.toString().trim().isEmpty()) content = true;
                cells.add(s.toString());
                check(cells.size() <= 64);
            }
            if (!cells.isEmpty()) rows.add(cells);
            check(rows.size() <= 1000);
        }
        if (content) blocks.add(map("rows",rows));
    }

    private void paragraph(Element p) throws Exception {
        Element props = one(p,"pPr");
        String style = val(props,"pStyle");
        String title = (style+" "+styles.get(style)).toLowerCase(Locale.ROOT).replace(" ","");
        int h = title.contains("heading1") || title.contains("title") || title.contains("judul1") ? 1 :
            title.contains("heading") || title.contains("judul") ? 2 : 0;
        List<Object> spans = new ArrayList<>();
        String num = val(props,"numId"), level = val(props,"ilvl");
        if (!num.isEmpty() && !num.equals("0")) {
            String key = num+":"+level;
            int count = counters.containsKey(key) ? counters.get(key)+1 : 1;
            counters.put(key,count);
            String fmt = formats.get(nums.get(num)+":"+level);
            spans.add(map("text", "decimal".equals(fmt) ? count+". " : "• "));
        }
        if (one(p,"object")!=null || one(p,"pict")!=null || one(p,"fldSimple")!=null) partial = true;
        for (Element e: children(p)) {
            if ("r".equals(e.getLocalName())) run(e,spans);
            else if ("hyperlink".equals(e.getLocalName()) || "ins".equals(e.getLocalName())) {
                for (Element r: children(e)) if ("r".equals(r.getLocalName())) run(r,spans);
            } else if ("sdt".equals(e.getLocalName()) || "AlternateContent".equals(e.getLocalName())) partial = true;
        }
        for (Object span: spans) {
            Map<?,?> s = (Map<?,?>)span;
            if (s.containsKey("image") || !s.get("text").toString().trim().isEmpty()) {
                blocks.add(map("heading",h,"spans",spans));
                break;
            }
        }
    }

    private void run(Element r, List<Object> spans) throws Exception {
        Element props = one(r,"rPr");
        boolean bold = enabled(props,"b"), italic = enabled(props,"i");
        for (Element e: children(r)) {
            String s;
            switch (e.getLocalName()) {
                case "t": s = e.getTextContent(); break;
                case "br": case "cr": s = "\n"; break;
                case "tab": s = "\t"; break;
                case "drawing":
                    String path = rels.get(attr(one(one(e,"inline"),"blip"),"embed"));
                    if (path == null || !path.toLowerCase(Locale.ROOT).matches(".*\\.(png|jpe?g)")) { partial = true; continue; }
                    byte[] bytes = data(path, 8 * MB);
                    if (bytes == null) { partial = true; continue; }
                    long px = dimensions.pixels(bytes);
                    if (px <= 0) { partial = true; continue; }
                    pixels += px;
                    check(px <= 12000000 && pixels <= 32000000 && ++images <= 128);
                    spans.add(map("image",bytes));
                    continue;
                default: continue;
            }
            spans.add(map("text",s,"bold",bold,"italic",italic));
        }
    }
}
