import com.example.readlyynes.Docx;
import java.util.*;
import java.io.*;
import java.nio.file.*;
import java.nio.charset.StandardCharsets;
import java.util.zip.*;
import javax.imageio.ImageIO;
import java.awt.image.BufferedImage;

public class FixtureTest {
    static final Path dir = Path.of("build","fixtures");
    static final String types = "<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'><Default Extension='png' ContentType='image/png'/><Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/><Override PartName='/word/document.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml'/></Types>";
    static final String rel = "<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'><Relationship Id='r1' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/";
    static final String prefix = "<w:document xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main' xmlns:r='http://schemas.openxmlformats.org/officeDocument/2006/relationships' xmlns:a='http://schemas.openxmlformats.org/drawingml/2006/main' xmlns:wp='http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing'><w:body>";
    static final String body = """
        <w:p><w:pPr><w:pStyle w:val='Heading1'/></w:pPr><w:r><w:t>Bab 1</w:t></w:r></w:p>
        <w:p><w:r><w:rPr><w:b/></w:rPr><w:t>pene</w:t></w:r><w:r><w:rPr><w:i/></w:rPr><w:t xml:space='preserve'>litian </w:t><w:br/><w:t>penelitian</w:t></w:r></w:p>
        <w:p><w:pPr><w:numPr><w:ilvl w:val='0'/><w:numId w:val='1'/></w:numPr></w:pPr><w:r><w:t>Daftar</w:t></w:r></w:p>
        <w:p><w:r><w:drawing><wp:inline><a:graphic><a:graphicData><a:blip r:embed='r1'/></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
        <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Sel A</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Sel B</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        """;
    static void add(ZipOutputStream z, String path, Object content) throws IOException {
        z.putNextEntry(new ZipEntry(path));
        z.write(content instanceof byte[] b ? b : content.toString().getBytes(StandardCharsets.UTF_8));
        z.closeEntry();
    }
    static File make(String name, String doc, String extra, int size) throws Exception {
        File file = dir.resolve(name+".docx").toFile();
        try (ZipOutputStream z = new ZipOutputStream(new FileOutputStream(file))) {
            add(z,"[Content_Types].xml",types);
            add(z,"_rels/.rels",rel+"officeDocument' Target='word/document.xml'/></Relationships>");
            add(z,"word/document.xml",doc);
            add(z,"word/_rels/document.xml.rels",rel+"image' Target='media/img.png'/></Relationships>");
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            ImageIO.write(new BufferedImage(100,50,BufferedImage.TYPE_INT_RGB),"png",out);
            add(z,"word/media/img.png",out.toByteArray());
            if (extra!=null) add(z,extra,new byte[size]);
        }
        return file;
    }
    static void reject(File file, long px) throws Exception {
        try { Docx.read(file,b->px); throw new AssertionError(file); }
        catch (IOException expected) {}
    }
    static void pdf(String name,int count,boolean scan) throws Exception {
        StringBuilder b = new StringBuilder("%PDF-1.4\n");
        List<String> objs = new ArrayList<>();
        objs.add("<< /Type /Catalog /Pages 2 0 R >>");
        String kids="";
        for(int i=0;i<count;i++) kids+=(4+2*i)+" 0 R ";
        objs.add("<< /Type /Pages /Count "+count+" /Kids ["+kids+"] >>");
        objs.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>");
        for(int i=0;i<count;i++){
            objs.add("<< /Type /Page /Parent 2 0 R /Resources << /Font << /F1 3 0 R >> >> /MediaBox [0 0 420 640] /Contents "+(5+2*i)+" 0 R >>");
            String data=scan?"q 128 0 0 128 50 400 cm BI /W 2 /H 2 /BPC 8 /CS /G /F /AHx ID 00FFFF00> EI Q\n":
                "BT /F1 20 Tf 50 550 Td (Penelitian halaman "+(i+1)+") Tj ET\n";
            objs.add("<< /Length "+data.length()+" >>\nstream\n"+data+"endstream");
        }
        StringBuilder xref=new StringBuilder("xref\n0 "+(objs.size()+1)+"\n0000000000 65535 f \n");
        int id=1;
        for(String obj:objs){
            xref.append(String.format(Locale.ROOT,"%010d 00000 n \n",b.length()));
            b.append(id++).append(" 0 obj\n").append(obj).append("\nendobj\n");
        }
        int start=b.length();
        b.append(xref).append("trailer\n<< /Root 1 0 R /Size "+id+" >>\nstartxref\n"+start+"\n%%EOF\n");
        Files.writeString(dir.resolve(name+".pdf"),b);
    }
    public static void main(String[] args) throws Exception {
        Files.createDirectories(dir);
        String doc = prefix+body+"<w:p><w:r><w:t>Paragraf berikutnya.</w:t></w:r></w:p>".repeat(500)+"</w:body></w:document>";
        File file=make("campuran",doc,null,0);
        Map<String,Object> result=Docx.read(file,b->5000);
        List<?> blocks=(List<?>)result.get("blocks");
        assert blocks.size()==505 && result.get("partial").equals(false);
        assert blocks.get(0).toString().contains("heading=1");
        assert blocks.get(1).toString().contains("bold=true") && blocks.get(1).toString().contains("italic=true");
        assert blocks.get(2).toString().contains("•");
        assert blocks.get(3).toString().contains("image=");
        assert blocks.get(4).toString().contains("[Sel A, Sel B]");
        reject(file,12000001);
        reject(make("traversal",doc,"../escape",1),1);
        reject(make("dtd","<!DOCTYPE x>"+doc,null,0),1);
        reject(make("large",doc,"word/unused",17000000),1);
        reject(make("empty",prefix+"</w:body></w:document>",null,0),1);
        pdf("halaman",30,false); pdf("pindai",1,true); pdf("panjang",200,false);
        System.out.println("OK: 505 blocks, styles, list, inline image, table and 5 rejection cases. PDF fixtures generated.");
    }
}
