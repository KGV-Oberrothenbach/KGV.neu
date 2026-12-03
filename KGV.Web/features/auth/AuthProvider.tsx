"use client";

import { createContext, type ReactNode, useCallback, useContext, useEffect, useRef, useState } from "react";
import {
  clearClub,
  clearSession,
  loadClub,
  signOut,
  type AppUserContext,
  type BrowserSession,
} from "../../lib/supabase-auth";
import { isSupabaseClubConfigured } from "../../lib/supabase/client-context";
import type { ClubContext } from "../../models/auth/club";
import { releaseAllBrowserEditLocks } from "../../services/concurrency/edit-lock-service";
import { loadAppUserContext } from "../../services/users/app-user-service";
import { loadMyCommunicationAreas, loadMyFachrechteV2, type FachrechtV2Row } from "../../services/users/fachrechte-v2-service";
import { signIn as signInWithPassword } from "../../services/auth/auth-service";
import { isPasskeyCancellation, registerPasskey as registerSupabasePasskey, signInWithPasskey as signInWithSupabasePasskey } from "../../services/auth/passkey-service";
import { resolveClub } from "../../services/auth/club-service";
import { restoreBrowserSession, startInactivityMonitor, startSessionRefreshMonitor } from "../../services/auth/session-service";

import type { CommunicationArea } from "../../models/communication/communication-item";

export type AuthStatus = "checking" | "club-selection" | "signed-out" | "signed-in" | "configuration-error" | "access-error";

type AuthContextValue = {
  status: AuthStatus;
  session: BrowserSession | null;
  appUserContext: AppUserContext | null;
  // AP-02.3A: nur ein lesender V2-Schattenstatus, nicht als API-Guard verwenden.
  fachrechteV2: readonly FachrechtV2Row[] | null;
  communicationAreas: readonly CommunicationArea[];
  fachrechteV2Status: "loading" | "ready" | "unavailable";
  club: ClubContext | null;
  message: string;
  selectClub: (code: string) => Promise<void>;
  login: (email: string, password: string) => Promise<void>;
  loginWithPasskey: () => Promise<void>;
  registerPasskey: () => Promise<void>;
  logout: (reason?: string) => void;
  changeClub: () => Promise<void>;
};

const AuthContext = createContext<AuthContextValue | null>(null);

export function AuthProvider({ children }: { children: ReactNode }) {
  const [status, setStatus] = useState<AuthStatus>("checking");
  const [session, setSession] = useState<BrowserSession | null>(null);
  const [appUserContext, setAppUserContext] = useState<AppUserContext | null>(null);
  const [fachrechteV2, setFachrechteV2] = useState<readonly FachrechtV2Row[] | null>(null);
  const [communicationAreas, setCommunicationAreas] = useState<readonly CommunicationArea[]>([]);
  const [fachrechteV2Status, setFachrechteV2Status] = useState<"loading" | "ready" | "unavailable">("unavailable");
  const [club, setClub] = useState<ClubContext | null>(null);
  const [message, setMessage] = useState("");
  const sessionRef = useRef<BrowserSession | null>(null);

  useEffect(() => {
    sessionRef.current = session;
  }, [session]);

  const establishSession = useCallback(async (candidate: BrowserSession, selectedClub: ClubContext) => {
    const userContext = await loadAppUserContext(selectedClub, candidate);
    sessionRef.current = candidate;
    setSession(candidate);
    setAppUserContext(userContext);
    setFachrechteV2(null); setCommunicationAreas([]);
    setFachrechteV2Status("loading");
    setStatus("signed-in");
  }, []);

  useEffect(() => {
    let selectedClub: ClubContext | null = null;
    void Promise.resolve().then(async () => {
      selectedClub = loadClub();
      if (!selectedClub) {
        setStatus("club-selection");
        return;
      }
      setClub(selectedClub);
      if (!isSupabaseClubConfigured(selectedClub)) {
        setStatus("configuration-error");
        return;
      }
      const existing = await restoreBrowserSession(selectedClub);
      if (!existing) { setStatus("signed-out"); return; }
      await establishSession(existing, selectedClub);
    }).catch((error: Error) => {
      const invalidSession = sessionRef.current;
      if (invalidSession && selectedClub) void signOut(selectedClub, invalidSession);
      clearSession(selectedClub);
      sessionRef.current = null;
      setSession(null);
      setAppUserContext(null);
      setMessage(error.message);
      setStatus("access-error");
    });
  }, [establishSession]);

  const logout = useCallback((reason = "") => {
    const currentSession = sessionRef.current;
    if (currentSession && club) void releaseAllBrowserEditLocks({ club, session: currentSession }).catch(() => undefined).finally(() => signOut(club, currentSession));
    clearSession(club);
    sessionRef.current = null;
    setSession(null);
    setAppUserContext(null);
    setFachrechteV2(null); setCommunicationAreas([]);
    setFachrechteV2Status("unavailable");
    setMessage(reason);
    setStatus("signed-out");
  }, [club]);

  const userId = session?.user.id;
  useEffect(() => {
    if (status !== "signed-in" || !userId) return;
    return startInactivityMonitor({
      vereinId: club?.vereinId,
      userId,
      onTimeout: () => logout("Du wurdest nach 15 Minuten Inaktivität automatisch abgemeldet."),
    });
  }, [status, userId, club?.vereinId, logout]);

  useEffect(() => {
    if (status !== "signed-in" || !session || !club) return;
    return startSessionRefreshMonitor({
      club,
      session,
      onSessionRefreshed: (refreshedSession) => {
        sessionRef.current = refreshedSession;
        setSession(refreshedSession);
      },
      onSessionExpired: () => logout(),
    });
  }, [status, session, club, logout]);

  // Die alte Session/Berechtigungsmaske bleibt bis AP-02.4 kompatibel.
  // Frisch serverseitig berechnete V2-Rechte werden in Demo angezeigt, aber
  // noch NICHT als alleiniger Navigations- oder API-Guard verwendet.
  useEffect(() => {
    if (status !== "signed-in" || !userId || !club) {
      setFachrechteV2(null); setCommunicationAreas([]);
      setFachrechteV2Status("unavailable");
      return;
    }
    let active = true;
    let inFlight = false;
    let rerunRequested = false;
    const refreshRights = async () => {
      if (!active) return;
      if (inFlight) { rerunRequested = true; return; }
      const candidate = sessionRef.current;
      if (!candidate || candidate.user.id !== userId) {
        setFachrechteV2(null); setCommunicationAreas([]);
        setFachrechteV2Status("unavailable");
        return;
      }
      inFlight = true;
      try {
        const [rights, areas] = await Promise.all([loadMyFachrechteV2(club, candidate), loadMyCommunicationAreas(club, candidate)]);
        if (active && sessionRef.current?.user.id === userId) {
          setFachrechteV2(rights);
          setCommunicationAreas(areas);
          setFachrechteV2Status("ready");
        }
      } catch {
        if (active) {
          // Die RPC fehlt derzeit in der ProduktivDB: niemals Rechte erfinden.
          setFachrechteV2(null); setCommunicationAreas([]);
          setFachrechteV2Status("unavailable");
        }
      } finally {
        inFlight = false;
        if (active && rerunRequested) { rerunRequested = false; void refreshRights(); }
      }
    };
    const onFocus = () => { void refreshRights(); };
    const onVisible = () => {
      if (document.visibilityState === "visible") void refreshRights();
    };
    void refreshRights();
    const timer = window.setInterval(() => { void refreshRights(); }, 60_000);
    window.addEventListener("focus", onFocus);
    window.addEventListener("kgv-fachrechte-changed", onFocus);
    document.addEventListener("visibilitychange", onVisible);
    return () => {
      active = false;
      window.clearInterval(timer);
      window.removeEventListener("focus", onFocus);
      window.removeEventListener("kgv-fachrechte-changed", onFocus);
      document.removeEventListener("visibilitychange", onVisible);
    };
  }, [status, userId, club]);

  const selectClub = useCallback(async (code: string) => {
    // A club selection starts a fresh authentication boundary. The prior
    // project's token may never become the candidate session for this club.
    clearSession(club ?? loadClub());
    const selectedClub = await resolveClub(code);
    setClub(selectedClub);
    setStatus("signed-out");
  }, []);

  const changeClub = useCallback(async () => {
    const currentSession = sessionRef.current;
    if (currentSession) {
      if (club) {
        try { await releaseAllBrowserEditLocks({ club, session: currentSession }); } catch { /* Der lokale Vereinswechsel darf nicht blockiert werden. */ }
        try { await signOut(club, currentSession); } catch { /* Der lokale Vereinswechsel darf nicht blockiert werden. */ }
      }
    }
    clearClub();
    sessionRef.current = null;
    setSession(null);
    setAppUserContext(null);
    setFachrechteV2(null); setCommunicationAreas([]);
    setFachrechteV2Status("unavailable");
    setClub(null);
    setMessage("");
    setStatus("club-selection");
  }, [club]);

  const login = useCallback(async (email: string, password: string) => {
    setMessage("");
    try {
      if (!club) throw new Error("Bitte zuerst einen Verein auswählen.");
      await establishSession(await signInWithPassword(club, email, password), club);
    } catch (error) {
      const invalidSession = sessionRef.current;
      if (invalidSession && club) void signOut(club, invalidSession);
      clearSession(club);
      sessionRef.current = null;
      setSession(null);
      setAppUserContext(null);
      setStatus("access-error");
      throw error;
    }
  }, [club, establishSession]);

  const loginWithPasskey = useCallback(async () => {
    setMessage("");
    if (!club) throw new Error("Bitte zuerst einen Verein auswählen.");
    try {
      await establishSession(await signInWithSupabasePasskey(club), club);
    } catch (error) {
      if (isPasskeyCancellation(error)) throw error;
      clearSession(club);
      sessionRef.current = null;
      setSession(null);
      setAppUserContext(null);
      setStatus("access-error");
      throw error;
    }
  }, [club, establishSession]);

  const registerPasskey = useCallback(async () => {
    if (!club || !sessionRef.current) throw new Error("Für die Passkey-Einrichtung ist eine bestätigte Anmeldung erforderlich.");
    await registerSupabasePasskey(club, sessionRef.current);
  }, [club]);

  return <AuthContext.Provider value={{ status, session, appUserContext, fachrechteV2, communicationAreas, fachrechteV2Status, club, message, selectClub, login, loginWithPasskey, registerPasskey, logout, changeClub }}>{children}</AuthContext.Provider>;
}

export function useAuth() {
  const value = useContext(AuthContext);
  if (!value) throw new Error("useAuth muss innerhalb eines AuthProvider verwendet werden.");
  return value;
}

export function useSelectedClub(): ClubContext {
  const { club } = useAuth();
  if (!club) throw new Error("Bitte zuerst einen Verein auswählen.");
  return club;
}
