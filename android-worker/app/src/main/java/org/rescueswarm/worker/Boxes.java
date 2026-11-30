package org.rescueswarm.worker;
import java.util.*;
import org.json.*;

/** Pure geometry shared by Android and JVM regression tests. Raw one-to-many YOLO output. */
public final class Boxes {
    public static final int SIZE=1280;
    public static final double CONF=.25, IOU=.70;
    public static JSONArray decode(float[][] output,int width,int height) throws Exception {
        if(output.length!=84)throw new IllegalArgumentException("Expected [84,N] YOLO output");
        double scale=Math.min((double)SIZE/width,(double)SIZE/height);
        int left=(SIZE-(int)Math.rint(width*scale))/2,top=(SIZE-(int)Math.rint(height*scale))/2;
        List<double[]> candidates=new ArrayList<>();
        for(int i=0;i<output[0].length;i++) {
            int cls=0;float score=output[4][i];
            for(int c=1;c<80;c++)if(output[4+c][i]>score){score=output[4+c][i];cls=c;}
            if(cls!=0 || !Float.isFinite(score) || score<CONF || score>1)continue;
            double cx=output[0][i],cy=output[1][i],w=output[2][i],h=output[3][i];
            if(!Double.isFinite(cx+cy+w+h)||w<=0||h<=0)continue;
            candidates.add(new double[]{cx-w/2,cy-h/2,cx+w/2,cy+h/2,score});
        }
        candidates.sort((a,b)->Double.compare(b[4],a[4]));
        List<double[]> kept=new ArrayList<>();
        for(double[] box:candidates) {
            boolean suppressed=false;for(double[] prev:kept)if(iou(box,prev)>IOU){suppressed=true;break;}
            if(!suppressed)kept.add(box);
        }
        JSONArray result=new JSONArray();
        for(double[] box:kept) {
            double x1=Math.max(0,(box[0]-left)/scale),y1=Math.max(0,(box[1]-top)/scale);
            double x2=Math.min(width,(box[2]-left)/scale),y2=Math.min(height,(box[3]-top)/scale);
            if(x2>x1&&y2>y1)result.put(new JSONObject().put("label","person").put("confidence",box[4])
                .put("box_xyxy",new JSONArray(new double[]{x1,y1,x2,y2})));
        }
        return result;
    }
    static double iou(double[] a,double[] b){double area=Math.max(0,Math.min(a[2],b[2])-Math.max(a[0],b[0]))*Math.max(0,Math.min(a[3],b[3])-Math.max(a[1],b[1]));return area/((a[2]-a[0])*(a[3]-a[1])+(b[2]-b[0])*(b[3]-b[1])-area);}
}
