import UIKit

extension UICollectionViewController {
    /// How far below the title the fade reaches.
    static let fade: CGFloat = 32

    /// Pictures run up under the title and the clock and fade out there, as in Apple's Photos. To be called once the
    /// list is there.
    func fadeTop() {
        collectionView.topEdgeEffect.style = .soft
        // iOS makes the effect as tall as the words over the list. Under the title alone it ends so soon that white
        // letters over a white photo can't be read, so the page has words of its own that end a little lower: a blank.
        // They also keep the effect in the grid as it opens, which iOS otherwise takes away until the page stands still.
        let words = UIView(), blank = UILabel(), edge = UIScrollEdgeElementContainerInteraction()
        blank.text = " "
        words.isUserInteractionEnabled = false
        words.accessibilityElementsHidden = true
        words.addSubview(blank)
        view.addSubview(words)
        edge.scrollView = collectionView
        edge.edge = .top
        words.addInteraction(edge)
        for view in [words, blank] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            words.topAnchor.constraint(equalTo: view.topAnchor), words.leadingAnchor.constraint(equalTo: view.leadingAnchor), words.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            words.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Self.fade),
            blank.leadingAnchor.constraint(equalTo: words.leadingAnchor), blank.bottomAnchor.constraint(equalTo: words.bottomAnchor),
        ])
        // iOS 26 darkens only a spot around a small blank, so there it fills the whole top. iOS 27 fades down to the
        // middle of the blank, so there it stays small, at the lower edge.
        if #unavailable(iOS 27) {
            NSLayoutConstraint.activate([blank.topAnchor.constraint(equalTo: words.topAnchor), blank.trailingAnchor.constraint(equalTo: words.trailingAnchor)])
        }
    }
}
