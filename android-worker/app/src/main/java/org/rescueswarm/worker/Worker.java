package org.rescueswarm.worker;
import java.net.*;
import java.io.*;
import java.util.concurrent.*;
import org.json.*;

/** One task at a time; independent heartbeat writer while inference runs. */
public final class Worker implements AutoCloseable {
    public interface Inference { JSONObject detect(byte[] bytes) throws Exception; }
    public interface Listener {void status(String message);}
    private volatile boolean stopped;
    private volatile Socket socket;
    private final Inference detector;private final Listener listener;private final String id,hash;
    public Worker(Inference detector,Listener listener,String id,String hash){this.detector=detector;this.listener=listener;this.id=id;this.hash=hash;}
    public void run(String host,int port) {
        // Explicit reconnect is deliberate: a closed stream may mean the batch finished.
        ScheduledExecutorService heartbeat=Executors.newSingleThreadScheduledExecutor();
        try(Socket connected=new Socket()) {
            socket=connected;if(stopped)return;
            connected.connect(new InetSocketAddress(host,port),10000);connected.setTcpNoDelay(true);
            OutputStream out=connected.getOutputStream();
            Wire.send(out,new JSONObject().put("type","hello").put("version",1).put("worker_id",id));
            listener.status("Connected as "+id+". Waiting for images.");
            heartbeat.scheduleWithFixedDelay(()->{try{Wire.send(out,new JSONObject().put("type","heartbeat"));}catch(Exception e){listener.status("Heartbeat failed; disconnected.");close();}},1,1,TimeUnit.SECONDS);
            while(!stopped) {
                Wire.Frame task=Wire.read(connected.getInputStream());Wire.validateTask(task);
                JSONObject h=task.header;
                long start=System.nanoTime();JSONObject result;
                try {result=detector.detect(task.payload);result.put("status","success");}
                catch(Exception e){result=new JSONObject().put("status","failure").put("error",e.getClass().getSimpleName()+": "+e.getMessage()).put("detections",new JSONArray());}
                result.put("processing_ms",(System.nanoTime()-start)/1e6).put("type","result")
                    .put("task_id",h.getInt("task_id")).put("attempt_id",h.getInt("attempt_id")).put("image_id",h.getString("image_id"))
                    .put("synthetic",false).put("detector","yolo26n")
                    .put("detector_config",new JSONObject().put("model","yolo26n").put("imgsz",Boxes.SIZE).put("conf",Boxes.CONF)
                        .put("runtime","onnxruntime-android-cpu").put("iou",Boxes.IOU).put("model_sha256",hash).put("threads",2));
                if(stopped)break;
                Wire.send(out,result);
                listener.status("Task "+h.getInt("task_id")+": "+result.getString("status")+", "+result.getJSONArray("detections").length()+" people, "+Math.round(result.getDouble("processing_ms"))+" ms. Result sent; acceptance is in coordinator report.");
            }
        } catch(EOFException e){listener.status("Coordinator closed the connection. Check its report; tap Connect for a new batch.");}
        catch(Exception e){if(!stopped)listener.status("Disconnected: "+e.getMessage()+". Tap Connect to retry.");}
        finally {heartbeat.shutdownNow();socket=null;}
    }
    public void close(){stopped=true;Socket s=socket;if(s!=null)try{s.close();}catch(IOException ignored){}}
}
