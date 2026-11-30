package org.rescueswarm.worker;

import android.content.Context;
import android.graphics.*;
import android.util.Size;
import java.io.*;
import java.nio.*;
import java.nio.file.*;
import java.util.*;
import ai.onnxruntime.*;
import org.json.*;

/** CPU baseline. ImageDecoder applies EXIF; coordinates refer to upright source pixels. */
public final class Detector implements AutoCloseable {
    private final OrtEnvironment env=OrtEnvironment.getEnvironment();
    private final OrtSession session;
    private final String input;
    public final String modelHash;
    public Detector(Context context) throws Exception {
        byte[] bytes;
        try(InputStream in=context.getAssets().open("yolo26n.onnx")){bytes=readBytes(in);}
        modelHash=Wire.sha256(bytes);
        JSONObject manifest;
        try(InputStream in=context.getAssets().open("model.json")){manifest=new JSONObject(new String(readBytes(in),java.nio.charset.StandardCharsets.UTF_8));}
        if(!modelHash.equals(manifest.getString("onnx_sha256")))throw new IOException("Model checksum mismatch");
        File model=new File(context.getFilesDir(),"yolo26n.onnx");
        // Keep the model file owned by the app, with asset integrity checked on every load.
        Files.write(model.toPath(),bytes);
        try(OrtSession.SessionOptions options=new OrtSession.SessionOptions()) {
            options.setIntraOpNumThreads(2);
            session=env.createSession(model.getAbsolutePath(),options);
        }
        input=session.getInputNames().iterator().next();
        long[] shape=((TensorInfo)session.getInputInfo().get(input).getInfo()).getShape();
        if(!Arrays.equals(shape,new long[]{1,3,Boxes.SIZE,Boxes.SIZE})){session.close();throw new IOException("Unexpected model input shape");}
    }
    public JSONObject detect(byte[] bytes) throws Exception {
        final int[] dims=new int[2];
        Bitmap decoded=ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes)),(decoder,info,source)->{
            Size size=info.getSize();dims[0]=size.getWidth();dims[1]=size.getHeight();
            if(dims[0]<=0||dims[1]<=0||dims[0]>30000||dims[1]>30000)throw new IllegalArgumentException("Image dimensions exceed limit");
            double scale=Math.min((double)Boxes.SIZE/dims[0],(double)Boxes.SIZE/dims[1]);
            decoder.setTargetSize(Math.max(1,(int)Math.rint(dims[0]*scale)),Math.max(1,(int)Math.rint(dims[1]*scale)));
            decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB));
        });
        int n=Boxes.SIZE, plane=n*n;
        Bitmap square=Bitmap.createBitmap(n,n,Bitmap.Config.ARGB_8888);
        try {
            Canvas canvas=new Canvas(square);canvas.drawColor(Color.rgb(114,114,114));
            canvas.drawBitmap(decoded,(n-decoded.getWidth())/2,(n-decoded.getHeight())/2,new Paint(Paint.FILTER_BITMAP_FLAG));
            int[] pixels=new int[plane];square.getPixels(pixels,0,n,0,0,n,n);
            FloatBuffer buffer=ByteBuffer.allocateDirect(3*plane*4).order(ByteOrder.nativeOrder()).asFloatBuffer();
            for(int c=0;c<3;c++)for(int pixel:pixels)buffer.put(((pixel>>(16-8*c))&255)/255f);
            buffer.rewind();
            try(OnnxTensor tensor=OnnxTensor.createTensor(env,buffer,new long[]{1,3,n,n});
                OrtSession.Result result=session.run(Collections.singletonMap(input,tensor))) {
                Object value=result.get(0).getValue();
                if(!(value instanceof float[][][]))throw new IOException("Unexpected model output type");
                return new JSONObject().put("detections",Boxes.decode(((float[][][])value)[0],dims[0],dims[1]))
                    .put("image_size",new JSONObject().put("width",dims[0]).put("height",dims[1]));
            }
        } finally {decoded.recycle();square.recycle();}
    }
    public void close() throws OrtException {session.close();}
    static byte[] readBytes(InputStream in) throws IOException {
        ByteArrayOutputStream out=new ByteArrayOutputStream();byte[] buffer=new byte[65536];int n;
        while((n=in.read(buffer))!=-1)out.write(buffer,0,n);return out.toByteArray();
    }
}
