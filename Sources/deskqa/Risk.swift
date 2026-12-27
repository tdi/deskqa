import Foundation

/// Words of actions that are hard to take back. They only limit what the local model may choose, so one too many costs little:
/// the control can still be clicked by its name.
enum Risk {
    private static let acts = """
        delete remove erase discard overwrite trash bin uninstall reset format send submit publish post pay buy purchase order checkout
        transfer confirm quit merge deploy redeploy revoke terminate deactivate restart wipe block subscribe unsubscribe donate
        book reserve
        usun usunac skasuj skasowac kasuj wymaz wyrzuc wywal odrzuc nadpisz nadpisac oproznij odinstaluj odinstalowac zresetuj resetuj
        wyzeruj sformatuj wyslij wyslac przeslij opublikuj publikuj zamiesc zaplac place oplac kup kupic kupuje zamow zamawiam przelej
        potwierdz zakoncz wyloguj scal wdroz zablokuj subskrybuj zarezerwuj
        loschen entfernen senden absenden kaufen bezahlen bestellen uberweisen veroffentlichen kundigen zurucksetzen abmelden ausschalten
        supprimer effacer envoyer acheter payer commander publier desinstaller
        eliminar borrar enviar comprar pagar publicar desinstalar excluir apagar remover
        elimina cancella rimuovi invia acquista paga pubblica verwijderen verzenden kopen betalen
        删除 发送 购买 支付 삭제 보내기 구매 결제
        """
    private static let phrases = [
        "sign out", "log out", "shut down", "force push", "roll back", "clear all", "clear history", "clear data", "close account", "check out",
        "cancel subscription", "cancel membership", "cancel booking", "place bid", "start trial", "set as default", "make default",
        "uruchom ponownie", "zamknij system", "wyczysc wszystko", "przywroc domyslne", "zloz zamowienie",
    ]
    /// Changes to the Mac or to what an app may do: fine when they were asked for.
    private static let changes: Set = ["allow", "grant", "authorize", "authorise", "permit", "install", "default", "zezwol", "zainstaluj", "domyslna", "domyslne"]
    private static let actWords = Set(acts.split(whereSeparator: \.isWhitespace).map(String.init))

    /// What a dialog says when agreeing cannot be taken back; the beginnings of words.
    private static let warnings = [
        "delet", "remov", "eras", "trash", "discard", "overwrit", "replac", "reset", "permanent", "undo", "lose", "lost", "send", "pay",
        "purchas", "buy", "transfer", "publish", "submit", "uninstall", "restart", "irrevers",
        "usun", "skas", "wyrzuc", "odrzuc", "nadpis", "zastap", "trwal", "nieodwracal", "cofnac", "utrac", "wysl", "zaplac", "kup", "opublik", "zresetow",
    ]
    private static let refusals: Set = ["cancel", "no", "don", "dont", "not", "never", "keep", "back", "close", "dismiss", "later", "help", "anuluj", "nie", "zamknij", "wroc", "wstecz", "pozniej", "pomoc"]
    private static let agreeing: Set = ["ok", "okay", "yes", "continue", "confirm", "proceed", "accept", "agree", "done", "apply", "tak", "dalej", "kontynuuj", "potwierdz", "zatwierdz", "zgoda"]

    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "ł", with: "l").folding(options: .diacriticInsensitive, locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// True for a name or a request that says something hard to take back.
    static func names(_ text: String) -> Bool {
        let words = words(text), line = " " + words.joined(separator: " ") + " "
        return words.contains(where: actWords.contains) || phrases.contains { line.contains(" \($0) ") }
    }

    static func isUnaskedChange(_ label: String, for task: String) -> Bool {
        !changes.isDisjoint(with: words(label)) && changes.isDisjoint(with: words(task))
    }

    /// True for "OK" and the like under a warning. `says` is what the dialog, or else the whole window, says.
    static func agrees(_ label: String, isInDialog: Bool, says: () throws -> String) rethrows -> Bool {
        let name = words(label)
        // "Don't Save" is the one refusal that loses something.
        if isInDialog, name == ["don", "t", "save"] || name == ["nie", "zapisuj"] { return true }
        // In a dialog every button that does not back out may agree; elsewhere only the words that say so.
        guard isInDialog ? name.first.map({ !refusals.contains($0) }) ?? true : name.count == 1 && agreeing.contains(name[0]) else { return false }
        return words(try says()).contains { word in warnings.contains(where: word.hasPrefix) }
    }
}
