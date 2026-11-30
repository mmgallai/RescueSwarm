package org.rescueswarm.worker;
import org.junit.Test;
import static org.junit.Assert.*;
import org.json.*;
import java.io.*;
import java.net.*;
import java.util.concurrent.*;

public class ProtocolTest {
    static byte[] frame(JSONObject header,byte[] payload) throws Exception {
        header.put("payload_bytes",payload.length);byte[] h=header.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8);
        ByteArrayOutputStream b=new ByteArrayOutputStream();DataOutputStream out=new DataOutputStream(b);out.writeInt(h.length);out.write(h);out.write(payload);return b.toByteArray();
    }
    static JSONObject task(byte[] data) throws Exception{return new JSONObject().put("type","task").put("task_id",7).put("attempt_id",2).put("image_id","sample.jpg").put("sha256",Wire.sha256(data));}
    @Test public void fragmentedReadPreservesPayload() throws Exception {
        byte[] payload={0,1,2,3};byte[] encoded=frame(task(payload),payload);
        InputStream chunks=new ByteArrayInputStream(encoded){@Override public synchronized int read(byte[] b,int off,int len){return super.read(b,off,Math.min(1,len));}};
        Wire.Frame f=Wire.read(chunks);Wire.validateTask(f);assertArrayEquals(payload,f.payload);
    }
    @Test public void rejectsBadLengthsAndTruncation() throws Exception {
        for(byte[] bytes:new byte[][]{{0,1,0,1},{-1,-1,-1,-1},{0,0,0,3,123}}){try{Wire.read(new ByteArrayInputStream(bytes));fail();}catch(IOException expected){}}
        for(Object size:new Object[]{-1,16777217,1.5,"3"}){
            byte[] h=new JSONObject().put("payload_bytes",size).toString().getBytes();ByteArrayOutputStream b=new ByteArrayOutputStream();DataOutputStream out=new DataOutputStream(b);out.writeInt(h.length);out.write(h);
            try{Wire.read(new ByteArrayInputStream(b.toByteArray()));fail();}catch(IOException expected){}
        }
    }
    @Test public void rejectsWrongChecksum() throws Exception {
        byte[] p={1};JSONObject h=task(p);h.put("sha256","bad");try{Wire.validateTask(new Wire.Frame(h,p));fail();}catch(IOException expected){}
    }
    @Test public void mapsNmsAndClassFilter() throws Exception {
        float[][] data=new float[84][3];
        for(int i=0;i<3;i++){data[0][i]=640;data[1][i]=640;data[2][i]=320;data[3][i]=320;data[4][i]=.8f-i*.1f;}
        data[5][2]=.9f;JSONArray result=Boxes.decode(data,4000,3000);
        assertEquals(1,result.length());JSONArray box=result.getJSONObject(0).getJSONArray("box_xyxy");
        assertEquals(1500,box.getDouble(0),.001);assertEquals(1000,box.getDouble(1),.001);assertEquals(2500,box.getDouble(2),.001);assertEquals(2000,box.getDouble(3),.001);
    }
    @Test public void heartbeatContinuesDuringInferenceAndResultIdentitySurvives() throws Exception {
        try(ServerSocket server=new ServerSocket(0)) {
            Worker worker=new Worker(bytes->{Thread.sleep(1600);return new JSONObject().put("detections",new JSONArray()).put("image_size",new JSONObject().put("width",10).put("height",20));},s->{},"android-test","hash");
            Thread thread=new Thread(()->worker.run("127.0.0.1",server.getLocalPort()));thread.start();
            try(Socket socket=server.accept()){
                socket.setSoTimeout(5000);assertEquals("hello",Wire.read(socket.getInputStream()).header.getString("type"));
                byte[] p={1,2};socket.getOutputStream().write(frame(task(p),p));
                int beats=0;JSONObject r;
                do{r=Wire.read(socket.getInputStream()).header;if(r.getString("type").equals("heartbeat"))beats++;}while(!r.getString("type").equals("result"));
                assertTrue(beats>0);assertEquals(7,r.getInt("task_id"));assertEquals(2,r.getInt("attempt_id"));assertFalse(r.getBoolean("synthetic"));assertEquals("sample.jpg",r.getString("image_id"));assertEquals("success",r.getString("status"));
            } finally{worker.close();thread.join(3000);assertFalse(thread.isAlive());}
        }
    }
    @Test public void modelErrorIsFailureNotEmptySuccess() throws Exception {
        try(ServerSocket server=new ServerSocket(0)) {
            Worker worker=new Worker(b->{throw new IOException("decode failed");},s->{},"android-test","hash");Thread t=new Thread(()->worker.run("127.0.0.1",server.getLocalPort()));t.start();
            try(Socket s=server.accept()){s.setSoTimeout(5000);Wire.read(s.getInputStream());byte[] p={1};s.getOutputStream().write(frame(task(p),p));JSONObject r=Wire.read(s.getInputStream()).header;assertEquals("failure",r.getString("status"));assertEquals(0,r.getJSONArray("detections").length());}
            finally{worker.close();t.join(3000);}
        }
    }
}
