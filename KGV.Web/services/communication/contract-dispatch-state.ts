import type { Dispatch } from "../../repositories/contracts/contract-dispatch-repository";

const labels: Record<Dispatch["status"], string> = {
  bereit: "Versand bereit",
  wird_versendet: "Versand läuft",
  versendet: "Versendet",
  teilweise_fehlerhaft: "Teilweise fehlgeschlagen",
  fehler: "Fehlgeschlagen",
};

export function describeContractDispatch(
  dispatch: Pick<Dispatch, "status" | "letzter_fehler">,
) {
  const error = dispatch.letzter_fehler?.trim() || null;
  const uncertain = dispatch.status === "wird_versendet" && error !== null;
  return {
    label: uncertain ? "Versandstatus unklar – Klärung erforderlich" : labels[dispatch.status],
    error,
    canSend: ["bereit", "fehler", "teilweise_fehlerhaft"].includes(dispatch.status),
    canRedispatch: dispatch.status === "versendet",
  };
}
