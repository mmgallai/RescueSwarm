package org.rescueswarm.worker;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.junit.*;
import org.junit.runner.RunWith;
import static org.junit.Assert.*;
import android.content.Context;
import android.os.Bundle;
import java.io.*;
import org.json.*;

@RunWith(AndroidJUnit4.class)
public class DeviceTest {
    @Test public void actualModelDecodesPhotoAndRejectsGarbage() throws Exception {
        Context app=InstrumentationRegistry.getInstrumentation().getTargetContext();
        Context test=InstrumentationRegistry.getInstrumentation().getContext();
        byte[] bytes;try(InputStream in=test.getAssets().open("bus.jpg")){bytes=Detector.readBytes(in);}
        try(Detector detector=new Detector(app)) {
            JSONObject result=detector.detect(bytes);
            assertEquals(810,result.getJSONObject("image_size").getInt("width"));assertEquals(1080,result.getJSONObject("image_size").getInt("height"));
            assertTrue(result.getJSONArray("detections").length()>=3);
            try(InputStream in=test.getAssets().open("bus-exif6.jpg")) {
                JSONObject rotated=detector.detect(Detector.readBytes(in));
                assertEquals(1080,rotated.getJSONObject("image_size").getInt("width"));
                assertEquals(810,rotated.getJSONObject("image_size").getInt("height"));
            }
            Bundle b=new Bundle();b.putString("stream","ANDROID_BUS_RESULT="+result+"\n");InstrumentationRegistry.getInstrumentation().sendStatus(0,b);
            try{detector.detect(new byte[]{1,2,3});fail("Garbage decoded");}catch(IOException expected){}
        }
    }
    @Test public void existingPythonCoordinatorAcceptsRealAndroidResults() throws Exception {
        Bundle args=InstrumentationRegistry.getArguments();String port=args.getString("coordinatorPort");
        Assume.assumeNotNull(port);
        Context app=InstrumentationRegistry.getInstrumentation().getTargetContext();
        try(Detector detector=new Detector(app)) {
            Worker worker=new Worker(detector::detect,s->android.util.Log.i("RescueSwarmTest",s),"android-instrumented",detector.modelHash);
            Thread t=new Thread(()->worker.run("127.0.0.1",Integer.parseInt(port)));t.start();t.join(120000);
            worker.close();t.join(5000);assertFalse("Worker hung after coordinator batch",t.isAlive());
            // Coordinator report is audited by the host script, not inferred from socket close.
        }
    }
    @Test public void twoWorkerRecovery() throws Exception {
        Bundle args=InstrumentationRegistry.getArguments();String port=args.getString("recoveryPort");Assume.assumeNotNull(port);
        java.util.concurrent.CountDownLatch assigned=new java.util.concurrent.CountDownLatch(1);
        try(Detector detector=new Detector(InstrumentationRegistry.getInstrumentation().getTargetContext())) {
            boolean drop=!"false".equals(args.getString("disconnect"));
            Worker doomed=new Worker(bytes->{assigned.countDown();if(drop)Thread.sleep(2000);return detector.detect(bytes);},s->{},"android-first",detector.modelHash);
            Worker survivor=new Worker(detector::detect,s->{},"android-survivor",detector.modelHash);
            Thread a=new Thread(()->doomed.run("127.0.0.1",Integer.parseInt(port)));
            Thread b=new Thread(()->survivor.run("127.0.0.1",Integer.parseInt(port)));
            a.start();b.start();try {
                assertTrue(assigned.await(30,java.util.concurrent.TimeUnit.SECONDS));if(drop)doomed.close();
                b.join(120000);assertFalse(b.isAlive());
            } finally {doomed.close();survivor.close();a.join(10000);b.join(10000);}
        }
    }
}
