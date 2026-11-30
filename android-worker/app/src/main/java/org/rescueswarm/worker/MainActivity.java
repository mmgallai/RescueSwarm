package org.rescueswarm.worker;
import android.app.Activity;
import android.os.*;
import android.view.WindowManager;
import android.widget.*;
import java.util.UUID;
import java.util.concurrent.*;

public final class MainActivity extends Activity {
    private final ExecutorService executor=Executors.newSingleThreadExecutor();
    private Detector detector;private volatile Worker worker;private TextView status;private Button connect;
    private String id;
    public void onCreate(Bundle state){super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        android.content.SharedPreferences prefs=getPreferences(MODE_PRIVATE);
        id=prefs.getString("worker_id",null);if(id==null){id="android-"+UUID.randomUUID().toString().substring(0,8);prefs.edit().putString("worker_id",id).apply();}
        LinearLayout layout=new LinearLayout(this);layout.setOrientation(LinearLayout.VERTICAL);
        int padding=(int)(16*getResources().getDisplayMetrics().density);
        layout.setPadding(padding,padding,padding,padding);
        ScrollView scroll=new ScrollView(this);scroll.addView(layout);
        scroll.setOnApplyWindowInsetsListener((view,insets)->{view.setPadding(insets.getSystemWindowInsetLeft(),insets.getSystemWindowInsetTop(),insets.getSystemWindowInsetRight(),insets.getSystemWindowInsetBottom());return insets.consumeSystemWindowInsets();});
        TextView title=new TextView(this);title.setText("RescueSwarm Android worker");title.setTextSize(23);layout.addView(title);
        TextView note=new TextView(this);note.setText("Keep this app visible. Connect to the coordinator on the same trusted Wi-Fi. CPU inference; not an iPhone speed equivalent.\n"+Build.MANUFACTURER+" "+Build.MODEL+" / Android "+Build.VERSION.RELEASE+"\n"+id);layout.addView(note);
        EditText host=new EditText(this);host.setHint("Coordinator IP address");host.setSingleLine();host.setText(prefs.getString("host",""));layout.addView(host);
        EditText port=new EditText(this);port.setHint("Port");port.setText("8765");port.setInputType(2);layout.addView(port);
        connect=new Button(this);connect.setText("Connect");connect.setEnabled(false);layout.addView(connect);
        Button stop=new Button(this);stop.setText("Disconnect");layout.addView(stop);
        status=new TextView(this);status.setText("Loading and verifying model…");status.setTextIsSelectable(true);layout.addView(status);setContentView(scroll);
        executor.submit(()->{try{detector=new Detector(this);runOnUiThread(()->{status.setText("Model ready. "+detector.modelHash.substring(0,12));connect.setEnabled(true);});}catch(Exception e){show("Model failed: "+e.getMessage());}});
        connect.setOnClickListener(v->{
            String address=host.getText().toString().trim();int p;
            try{p=Integer.parseInt(port.getText().toString());if(address.isEmpty()||p<1||p>65535)throw new IllegalArgumentException();}catch(Exception e){show("Enter a hostname/IP and port 1–65535.");return;}
            prefs.edit().putString("host",address).apply();connect.setEnabled(false);
            Worker current=new Worker(detector::detect,this::show,id,detector.modelHash);worker=current;
            executor.submit(()->{current.run(address,p);runOnUiThread(()->{if(worker==current){worker=null;connect.setEnabled(true);}});});
        });
        stop.setOnClickListener(v->{if(worker!=null)worker.close();show("Disconnect requested.");});
    }
    private void show(String message){android.util.Log.i("RescueSwarm",message);runOnUiThread(()->status.setText(message));}
    @Override public void onStop(){if(worker!=null){worker.close();show("App backgrounded; disconnected so the coordinator can reassign work.");}super.onStop();}
    @Override public void onDestroy(){if(worker!=null)worker.close();executor.submit(()->{if(detector!=null)try{detector.close();}catch(Exception ignored){}});executor.shutdown();super.onDestroy();}
}
