// Precomputes Utf8Helper.getAllowedCharsets() of JPEXS (same algorithm) so the browser build can skip it.
import java.nio.*; import java.nio.charset.*; import java.util.*;
public class CharsetScan { public static void main(String[] a){
  List<String> v = Arrays.asList("GB2312","Shift_JIS","UTF-8","UTF-16","UTF16-BE","UTF-16-LE","UTF-32","UTF-32LE","UTF-32BE");
  List<String> out = new ArrayList<>();
  for (Map.Entry<String,Charset> e : Charset.availableCharsets().entrySet()) {
    Charset c = e.getValue(); int mx=0, mn=Integer.MAX_VALUE;
    try { for (int i=0;i<65536;i++){ int l=c.encode(""+(char)i).remaining(); if(l>mx)mx=l; if(l<mn)mn=l; }
      if ((mn==mx && mn==1) || v.contains(e.getKey())) out.add(e.getKey());
    } catch (UnsupportedOperationException x) {}
  }
  System.out.println(String.join(",", out)); System.err.println(Charset.availableCharsets().size()+" total, "+out.size()+" allowed");
}}
