package org.rescueswarm.worker;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import org.json.*;

/** Same length-prefixed JSON/binary protocol as Python and Swift. */
public final class Wire {
    public static final int MAX_HEADER=65536, MAX_PAYLOAD=16*1024*1024;
    public static final class Frame {
        public final JSONObject header; public final byte[] payload;
        public Frame(JSONObject h, byte[] p) {header=h;payload=p;}
    }
    public static Frame read(InputStream stream) throws Exception {
        DataInputStream in=new DataInputStream(stream);
        int n=in.readInt();
        if(n<1 || n>MAX_HEADER) throw new IOException("Invalid header length");
        byte[] bytes=new byte[n];in.readFully(bytes);
        JSONObject h=new JSONObject(new String(bytes,StandardCharsets.UTF_8));
        Object count=h.get("payload_bytes");
        if(!(count instanceof Integer) || (Integer)count<0 || (Integer)count>MAX_PAYLOAD)
            throw new IOException("Invalid payload length");
        byte[] payload=new byte[(Integer)count];in.readFully(payload);
        return new Frame(h,payload);
    }
    public static void send(OutputStream stream, JSONObject header) throws Exception {
        header.put("payload_bytes",0);
        byte[] bytes=header.toString().getBytes(StandardCharsets.UTF_8);
        if(bytes.length>MAX_HEADER) throw new IOException("Header too large");
        // All callers synchronize on the same output stream, including heartbeats.
        synchronized(stream) {DataOutputStream out=new DataOutputStream(stream);out.writeInt(bytes.length);out.write(bytes);out.flush();}
    }
    public static String sha256(byte[] bytes) throws Exception {
        byte[] digest=MessageDigest.getInstance("SHA-256").digest(bytes);
        StringBuilder text=new StringBuilder();for(byte b:digest)text.append(String.format("%02x",b&255));return text.toString();
    }
    public static void validateTask(Frame f) throws Exception {
        JSONObject h=f.header;
        if(!"task".equals(h.getString("type")) || f.payload.length==0)throw new IOException("Expected image task");
        for(String k:new String[]{"task_id","attempt_id"}) {
            Object v=h.get(k);if(!(v instanceof Integer) || (Integer)v<(k.equals("attempt_id")?1:0))throw new IOException("Invalid "+k);
        }
        if(h.getString("image_id").isEmpty() || !sha256(f.payload).equals(h.getString("sha256")))throw new IOException("Image identity/checksum mismatch");
    }
}
