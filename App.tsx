import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState, StyleSheet, Text, View } from 'react-native';
import { StatusBar } from 'expo-status-bar';
import * as SplashScreen from 'expo-splash-screen';
import * as Notifications from 'expo-notifications';
import { useFonts } from 'expo-font';
import { Heebo_400Regular, Heebo_700Bold, Heebo_800ExtraBold } from '@expo-google-fonts/heebo';
import { SecularOne_400Regular } from '@expo-google-fonts/secular-one';
import { SafeAreaProvider } from 'react-native-safe-area-context';

import { configured, fetchSnapshot, loadCached, markOpened, type Gift, type Snapshot } from './src/api';
import { askPermission, scheduleAll } from './src/notifications';
import { HomeScreen } from './src/screens/HomeScreen';
import { GiftScreen } from './src/screens/GiftScreen';
import { Celebration } from './src/components/motion';
import { C, F, PALETTE } from './src/theme';

SplashScreen.preventAutoHideAsync().catch(() => {});

export default function App() {
  const [fontsLoaded] = useFonts({ Heebo_400Regular, Heebo_700Bold, Heebo_800ExtraBold, SecularOne_400Regular });
  const [snap, setSnap] = useState<Snapshot | null>(null);
  const [ready, setReady] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [offline, setOffline] = useState(false);
  const [openId, setOpenId] = useState<string | null>(null);
  const [burst, setBurst] = useState(0);
  const [, setTick] = useState(0);
  const pendingOpen = useRef<string | null>(null);
  const lastFetch = useRef(0);
  const celebratedBday = useRef(false);

  const refresh = useCallback(async () => {
    lastFetch.current = Date.now();
    try {
      const s = await fetchSnapshot();
      setSnap(s);
      setOffline(false);
      scheduleAll(s).catch(() => {});
      return s;
    } catch {
      setOffline(true);
      return null;
    }
  }, []);

  // טעינה ראשונה: קודם מה ששמור בטלפון, אחר כך מהשרת
  useEffect(() => {
    (async () => {
      const cached = await loadCached();
      if (cached) setSnap(cached);
      await refresh();
      setReady(true);
      askPermission().catch(() => {});
    })();
  }, []);

  // שעון שרץ כל שנייה; מרענן כשמתנה אמורה להיפתח, וכל דקה
  const snapRef = useRef<Snapshot | null>(null);
  snapRef.current = snap;
  useEffect(() => {
    const t = setInterval(() => {
      setTick((n) => n + 1);
      const cur = snapRef.current;
      if (!cur) return;
      const now = Date.now() + cur.offset;
      const due = cur.data.gifts.some((g) => !g.unlocked && new Date(g.unlock_at).getTime() <= now);
      const since = Date.now() - lastFetch.current;
      if ((due && since > 3000) || since > 60_000) refresh();
    }, 1000);
    return () => clearInterval(t);
  }, [refresh]);

  // חזרה לאפליקציה מהרקע
  useEffect(() => {
    const sub = AppState.addEventListener('change', (st) => { if (st === 'active') refresh(); });
    return () => sub.remove();
  }, [refresh]);

  // לחיצה על התראה: פותחים את המתנה שלה
  const response = Notifications.useLastNotificationResponse();
  useEffect(() => {
    const id = response?.notification.request.content.data?.giftId as string | undefined;
    if (!id) return;
    pendingOpen.current = id;
    refresh().then((s) => {
      const g = s?.data.gifts.find((x) => x.id === pendingOpen.current);
      if (g?.unlocked) setOpenId(g.id);
      pendingOpen.current = null;
    });
  }, [response]);

  useEffect(() => {
    if (fontsLoaded && ready) SplashScreen.hideAsync().catch(() => {});
  }, [fontsLoaded, ready]);

  const now = snap ? Date.now() + snap.offset : Date.now();

  // בלונים כשנכנסים ליום ההולדת
  useEffect(() => {
    if (!snap || celebratedBday.current) return;
    if (now >= new Date(snap.data.birthday_at).getTime()) {
      celebratedBday.current = true;
      setTimeout(() => setBurst((b) => b + 1), 600);
    }
  }, [snap, now]);

  const patchGift = (id: string, p: Partial<Gift>) =>
    setSnap((cur) => cur && { ...cur, data: { ...cur.data, gifts: cur.data.gifts.map((g) => (g.id === id ? { ...g, ...p } : g)) } });

  if (!fontsLoaded || !ready) return null;

  if (!configured || (!snap && offline)) {
    return (
      <View style={s.center}>
        <Text style={s.msgTitle}>{configured ? 'אין חיבור לאינטרנט' : 'חסרות הגדרות'}</Text>
        <Text style={s.msg}>{configured ? 'צריך אינטרנט בפעם הראשונה. נסי שוב בעוד רגע.' : 'האפליקציה נבנתה בלי כתובת השרת. ראו README, שלב GitHub Secrets.'}</Text>
      </View>
    );
  }
  if (!snap) return null;

  const gifts = snap.data.gifts;
  const idx = gifts.findIndex((g) => g.id === openId);
  const open = idx >= 0 ? gifts[idx] : null;
  let kicker = '';
  if (open) {
    const same = gifts.filter((g) => g.kind === open.kind);
    const n = same.findIndex((g) => g.id === open.id) + 1;
    kicker = open.kind === 'day' ? 'מתנה ' + n + ' מתוך ' + same.length : 'הפתעה ' + n + ' מתוך ' + same.length;
  }

  return (
    <SafeAreaProvider>
      <StatusBar style={open ? 'dark' : 'light'} />
      {open ? (
        <GiftScreen
          key={open.id}
          gift={open}
          color={PALETTE[idx % PALETTE.length]}
          kicker={kicker}
          onBack={() => setOpenId(null)}
          onUnwrap={(g) => {
            patchGift(g.id, { opened: true });
            setBurst((b) => b + 1);
            markOpened(g.id).catch(() => {});
          }}
          onSolved={(g, reveal) => {
            patchGift(g.id, { solved: true, reveal });
            setBurst((b) => b + 1);
          }}
        />
      ) : (
        <HomeScreen
          data={snap.data}
          now={now}
          refreshing={refreshing}
          onRefresh={async () => { setRefreshing(true); await refresh(); setRefreshing(false); }}
          onOpen={(g) => setOpenId(g.id)}
        />
      )}
      {offline && <Text style={s.offline}>אין חיבור · מוצג המידע האחרון</Text>}
      <Celebration burst={burst} />
    </SafeAreaProvider>
  );
}

const s = StyleSheet.create({
  center: { flex: 1, backgroundColor: C.purple, alignItems: 'center', justifyContent: 'center', padding: 32, gap: 10 },
  msgTitle: { fontFamily: F.display, fontSize: 26, color: C.white },
  msg: { fontFamily: F.body, fontSize: 16, color: C.lilac, textAlign: 'center', lineHeight: 24 },
  offline: { position: 'absolute', bottom: 28, alignSelf: 'center', backgroundColor: C.ink, color: C.white, fontFamily: F.bold, fontSize: 13, paddingHorizontal: 14, paddingVertical: 6, borderRadius: 14, overflow: 'hidden' },
});
